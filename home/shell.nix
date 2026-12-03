{ inputs, pkgs, ... }:

{
  imports = [ inputs.nix-index-database.homeModules.nix-index ];

  # Keeps unlocked keys in memory for the session
  services.ssh-agent.enable = true;

  programs.ssh = {
    enable = true;
    enableDefaultConfig = false;
    package = pkgs.openssh_gssapi; # stock openssh is built without Kerberos

    # Option names are the same as in ~/.ssh/config (see `man ssh_config`)
    settings = {
      # Applies to every host
      "*" = {
        AddKeysToAgent = "yes";
        IdentitiesOnly = true; # offer ONLY the key listed for that host
      };

      # ── Personal ───────────────────────────────
      "github.com" = {
        User = "git";
        IdentityFile = "~/.ssh/id_ed25519_personal";
      };

      # ── KDE ────────────────────────────────────
      "invent.kde.org" = {
        User = "git";
        IdentityFile = "~/.ssh/id_ed25519_kde";
      };

      # KEcolab, reached through the raspi jump host
      "kecolab-pi" = {
        HostName = "212.121.157.20";
        User = "karan";
        IdentityFile = "~/.ssh/id_ed25519_kde";
      };
      "kecolab" = {
        HostName = "192.168.170.23";
        User = "kecolab";
        IdentityFile = "~/.ssh/id_ed25519_kde";
        ProxyJump = "kecolab-pi";
      };
      # Tunnel for RDP: run `ssh -N kecolab-rdp`, then point krdc at 127.0.0.1:13389
      "kecolab-rdp" = {
        HostName = "212.121.157.20";
        User = "karan";
        IdentityFile = "~/.ssh/id_ed25519_kde";
        LocalForward = "13389 192.168.170.23:3389";
        ExitOnForwardFailure = true; # stop with an error if 13389 is already taken
      };

      # ── CERN ───────────────────────────────────
      "gitlab.cern.ch" = {
        User = "git";
        Port = 7999; # CERN GitLab uses SSH on port 7999
        IdentityFile = "~/.ssh/id_ed25519_cern";
      };
      "lxplus" = {
        # ssh lxplus
        HostName = "lxplus.cern.ch";
        User = "karanjot";
        IdentityFile = "~/.ssh/id_ed25519_cern"; # fallback when there's no ticket
        GSSAPIAuthentication = true;
        GSSAPIDelegateCredentials = true; # forwards the ticket so EOS/AFS work on lxplus
      };

      # ── WLCG ───────────────────────────────────
      "wlcg-dev" = {
        HostName = "188.185.68.185";
        User = "root"; # OpenStack puts the key-pair on root
        IdentityFile = "~/.ssh/id_ed25519_cern"; # uploaded to OpenStack as delorean-fm-wlcg
      };

      # XRootD collector VMs, reached through lxplus and logged in with the Kerberos ticket.
      # Kerberos needs the DNS names here; an IP has no host principal.
      "wlcg-lhcb wlcg-atlas wlcg-cms-pilot wlcg-alice wlcg-cms" = {
        User = "root";
        ProxyJump = "lxplus";
        GSSAPIAuthentication = true;
        GSSAPIDelegateCredentials = true;
      };
      "wlcg-lhcb".HostName = "test-lhcb-xrootd-collector.cern.ch"; # 188.184.89.52
      "wlcg-atlas".HostName = "test-atlas-xrootd-collector.cern.ch"; # 188.185.64.139
      "wlcg-cms-pilot".HostName = "test-cms-pilot-xrootd-collector.cern.ch"; # 188.185.69.185
      "wlcg-alice".HostName = "test-alice-xrootd-collector.cern.ch"; # 188.185.115.7
      "wlcg-cms".HostName = "test-cms-xrootd-collector.cern.ch"; # 188.185.113.229
    };
  };

  # zsh, the prompt and the terminal tools live in terminal.nix (shared with lazarus)
  home.shellAliases.nap = "systemctl suspend";

  # Per-project tools: cd into a folder with a .envrc and its packages load
  programs.direnv = {
    enable = true;
    nix-direnv.enable = true; # caches the environment, so cd is instant
  };

  # , <program> runs anything from nixpkgs without installing it;
  # unknown commands tell you which package has them
  programs.nix-index-database.comma.enable = true;
}
