# The notetaker: records a meeting (your mic and what the laptop plays),
# writes it out with Whisper, and has the local model turn it into notes.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.wallace.notes;
  hyper = config.wallace.hyperKey;
  c = config.lib.stylix.colors.withHashtag;

  inherit (import ../dictation/whisper.nix { inherit config pkgs; }) model;
  inherit (import ../joi/shared.nix { inherit config pkgs; }) modelPort joiPower;

  # The recording pill in the bottom left: a red dot and a clock while it
  # records (SIGUSR1 for writing the notes, SIGUSR2 to close)
  pill = pkgs.stdenv.mkDerivation {
    name = "notetaker-pill";
    dontUnpack = true;
    nativeBuildInputs = [
      pkgs.wrapGAppsHook3
      pkgs.gobject-introspection
    ];
    buildInputs = [
      pkgs.gtk3
      pkgs.gtk-layer-shell
    ];
    installPhase = ''
      install -Dm755 ${pkgs.writeScript "notetaker-pill" ''
        #!${
          pkgs.python3.withPackages (ps: [
            ps.pygobject3
            ps.pycairo
          ])
        }/bin/python3
        ${builtins.readFile ./pill.py}
      ''} $out/bin/notetaker-pill
    '';
    preFixup = ''
      gappsWrapperArgs+=(
        --set NOTES_BG "${c.base00}"
        --set NOTES_BORDER "${c.base02}"
        --set NOTES_FG "${c.base05}"
        --set NOTES_REC "${c.base08}"
        --set NOTES_BUSY "${c.base0E}"
        --set NOTES_FONT "${config.stylix.fonts.monospace.name}"
      )
    '';
  };

  prompt = ''
    You write meeting notes from a speech-to-text transcript. The transcript
    has no speaker names and some words are misheard. Use only what it says.
    Reply in Markdown, in exactly this shape:

    Title: <3 to 6 words>

    ## Summary
    <3 to 6 sentences>

    ## Decisions
    - <decision>

    ## Action items
    - [ ] <who, if said>: <what>

    Write "None" under a heading that has nothing.
  '';

  notetaker = pkgs.writeShellApplication {
    name = "notetaker";
    runtimeInputs = [
      pkgs.pipewire
      pkgs.sox
      pkgs.whisper-cpp-vulkan
      pkgs.curl
      pkgs.jq
      pkgs.libnotify
      pkgs.xdg-utils
      pill
    ];
    text = ''
      # On disk, since an hour of audio is ~230MB
      dir="${config.xdg.cacheHome}/notetaker"
      notes="${cfg.dir}"
      mkdir -p "$dir"

      recording() {
        id=$(cat "$dir/current" 2>/dev/null) &&
          kill -0 "$(cat "$dir/$id/mic.pid" 2>/dev/null)" 2>/dev/null
      }

      start() {
        id=$(date +%s)
        rec="$dir/$id"
        mkdir -p "$rec"
        echo "$id" > "$dir/current"
        pw-record --rate 16000 --channels 1 --format s16 "$rec/mic.wav" &
        echo $! > "$rec/mic.pid"
        # The other side of the call: whatever goes to the speakers or headphones
        pw-record -P '{ stream.capture.sink = true }' --rate 16000 --channels 1 --format s16 "$rec/sys.wav" &
        echo $! > "$rec/sys.pid"
        notetaker-pill "$rec" &
        echo $! > "$rec/pill.pid"
      }

      stop() {
        id=$(cat "$dir/current")
        rm -f "$dir/current"
        rec="$dir/$id"
        pill=$(cat "$rec/pill.pid" 2>/dev/null || true)
        # The pill closes however this ends. On a failure the audio stays for another try.
        finish() {
          local status=$?
          kill -USR2 "$pill" 2>/dev/null || true
          if [ "$status" -ne 0 ]; then
            notify-send --app-name=Notetaker "Notetaker failed" "The recording is kept in $rec"
          fi
        }
        trap finish EXIT

        # SIGINT lets pw-record finish writing the WAV header
        for side in mic sys; do
          pid=$(cat "$rec/$side.pid" 2>/dev/null || true)
          kill -INT "$pid" 2>/dev/null || true
          while kill -0 "$pid" 2>/dev/null; do sleep 0.05; done
        done
        minutes=$(( ($(date +%s) - id + 30) / 60 ))

        # Skip accidental taps
        if [ $(( $(date +%s) - id )) -lt 5 ]; then
          rm -rf "$rec"
          exit 0
        fi
        kill -USR1 "$pill" 2>/dev/null || true

        # One track for Whisper; sox -m pads the shorter one with silence
        if [ -s "$rec/sys.wav" ]; then
          sox -m "$rec/mic.wav" "$rec/sys.wav" "$rec/mix.wav" norm -1
        else
          cp "$rec/mic.wav" "$rec/mix.wav"
        fi
        # One line per stretch of speech, without Whisper's sound tags like [BLANK_AUDIO]
        whisper-cli -m ${model} -f "$rec/mix.wav" -nt -np -l en -t 8 2>/dev/null \
          | sed -E 's/\[[^]]*\]|\([^)]*\)//g; s/ +/ /g; s/^ //; s/ $//; /^$/d' > "$rec/transcript.txt"
        if [ ! -s "$rec/transcript.txt" ]; then
          notify-send --app-name=Notetaker "Notetaker" "Heard nothing to take notes on"
          rm -rf "$rec"
          exit 0
        fi

        # The model runs while Joi is awake, so wake her if she isn't.
        # She falls back asleep on her own once she's idle.
        up() { curl -sf http://127.0.0.1:${toString modelPort}/health >/dev/null; }
        if ! up; then
          ${joiPower}/bin/joi-power on
          for _ in $(seq 240); do up && break; sleep 0.5; done
        fi
        jq -n --rawfile t "$rec/transcript.txt" --arg p ${lib.escapeShellArg prompt} \
          '{model: "local", temperature: 0.3, messages: [{role: "system", content: $p}, {role: "user", content: $t}]}' \
          > "$rec/request.json"
        reply=$(curl -sf -m 900 -H "Content-Type: application/json" -d @"$rec/request.json" \
          http://127.0.0.1:${toString modelPort}/v1/chat/completions \
          | jq -r '.choices[0].message.content // empty') || reply=""

        # Small models like to dress the title up as **Title:** or # Title:
        reply=$(sed '/./,$!d' <<<"$reply")
        title=$(sed -nE '1s/^[*# ]*Title:[* ]*//p' <<<"$reply" | tr -d '/\\:*?"<>|#' | tr -s ' ' | cut -c1-60)
        if [ -n "$title" ]; then
          body=$(sed '1d' <<<"$reply" | sed '/./,$!d')
        elif [ -n "$reply" ]; then
          body=$reply
        else
          body="The summary failed; the transcript is below."
        fi
        title=''${title:-Meeting}

        mkdir -p "$notes"
        file="$notes/$(date -d "@$id" '+%Y-%m-%d %H%M') $title.md"
        {
          printf -- '---\ndate: %s\nduration: %s min\ntags: [meeting]\n---\n\n' \
            "$(date -d "@$id" '+%Y-%m-%dT%H:%M')" "$minutes"
          printf '%s\n\n## Transcript\n\n' "$body"
          cat "$rec/transcript.txt"
        } > "$file"
        rm -rf "$rec"

        kill -USR2 "$pill" 2>/dev/null || true
        action=$(timeout 120 notify-send --app-name=Notetaker -A open=Open "Meeting notes saved" "$title" || true)
        if [ "$action" = open ]; then
          xdg-open "obsidian://open?path=$(jq -rn --arg f "$file" '$f | @uri')"
        fi
      }

      case "''${1:-toggle}" in
        start) recording || start ;;
        stop) if recording; then stop; fi ;;
        toggle) if recording; then stop; else start; fi ;;
      esac
    '';
  };
in
{
  options.wallace.notes.dir = lib.mkOption {
    type = lib.types.str;
    default = "${config.home.homeDirectory}/Documents/Meetings";
    defaultText = lib.literalExpression ''"''${config.home.homeDirectory}/Documents/Meetings"'';
    description = "Where the notetaker saves a markdown note for each meeting.";
  };

  config = {
    home.packages = [ notetaker ];

    # Hyper + R starts recording a meeting, and again stops it and writes the notes
    wayland.windowManager.sway.config.keybindings = lib.mkOptionDefault {
      "--no-repeat ${hyper}+r" = "exec ${notetaker}/bin/notetaker toggle";
    };
  };
}
