import array
import math
import os
import signal
import sys
import time

import cairo
import gi

gi.require_version("Gtk", "3.0")
gi.require_version("GtkLayerShell", "0.1")
gi.require_version("GLibUnix", "2.0")
gi.require_foreign("cairo")
from gi.repository import GLib, GLibUnix, Gtk, GtkLayerShell  # noqa: E402

# `notetaker-pill DIR`: DIR holds the mic.wav and sys.wav being recorded
REC = sys.argv[1]
WAVS = [os.path.join(REC, name) for name in ("mic.wav", "sys.wav")]
W, H = 76, 22


def rgb(hex_color):
    return tuple(int(hex_color[i:i + 2], 16) / 255 for i in (1, 3, 5))


BG, BORDER = rgb(os.environ["NOTES_BG"]), rgb(os.environ["NOTES_BORDER"])
FG, REC_DOT, BUSY = rgb(os.environ["NOTES_FG"]), rgb(os.environ["NOTES_REC"]), rgb(os.environ["NOTES_BUSY"])
FONT = os.environ.get("NOTES_FONT", "monospace")

began = time.monotonic()
start = None  # set on the first frame, once the pill is on screen
level = 0.0
busy_at = None
done_at = None
last_size, last_grew = 0, began


def read_level(wav):
    # Loudness of the last 50ms that pw-record wrote
    try:
        size = os.path.getsize(wav)
        if size < 44 + 1600:
            return 0.0
        with open(wav, "rb") as f:
            f.seek((size - 1600) & ~1)
            samples = array.array("h", f.read(1600))
    except OSError:
        return 0.0
    rms = math.sqrt(sum(s * s for s in samples) / max(len(samples), 1))
    return min(1.0, rms / 3000) ** 0.6


def rounded(cr, x, y, w, h, r):
    cr.new_sub_path()
    cr.arc(x + w - r, y + r, r, -math.pi / 2, 0)
    cr.arc(x + w - r, y + h - r, r, 0, math.pi / 2)
    cr.arc(x + r, y + h - r, r, math.pi / 2, math.pi)
    cr.arc(x + r, y + r, r, math.pi, 3 * math.pi / 2)
    cr.close_path()


def clamp(x):
    return max(0.0, min(1.0, x))


def springy(x):
    # Ease out with a small overshoot
    x -= 1
    return 1 + 2.7 * x ** 3 + 1.7 * x ** 2


def clock(seconds):
    m, s = divmod(int(seconds), 60)
    h, m = divmod(m, 60)
    return f"{h}:{m:02}:{s:02}" if h else f"{m:02}:{s:02}"


def draw(_widget, cr):
    global start
    if start is None:
        start = time.monotonic()
    t = time.monotonic() - start
    cr.set_operator(cairo.OPERATOR_CLEAR)
    cr.paint()
    cr.set_operator(cairo.OPERATOR_OVER)

    if done_at is None:
        scale = springy(clamp(t / 0.35))
    else:
        scale = 1 - springy(clamp((t - done_at) / 0.25))
        if scale <= 0.02:
            Gtk.main_quit()
            return
    cr.translate(W / 2, H / 2)
    cr.scale(scale, scale)
    cr.translate(-W / 2, -H / 2)

    rounded(cr, 0.5, 0.5, W - 1, H - 1, (H - 1) / 2)
    cr.set_source_rgb(*BG)
    cr.fill_preserve()
    cr.set_source_rgb(*BORDER)
    cr.set_line_width(1)
    cr.stroke()

    if busy_at is None:
        # A red dot that breathes, and swells a little when someone talks
        r = 3 + 0.4 * math.sin(t * 3) + 1.5 * level
        cr.set_source_rgba(*REC_DOT, 0.75 + 0.25 * math.sin(t * 3))
        cr.arc(13, H / 2, r, 0, 2 * math.pi)
        cr.fill()
    else:
        # Three dots taking turns to hop while the notes get written
        cr.set_source_rgb(*BUSY)
        for i in range(3):
            hop = max(0.0, math.sin(t * 6 - i * 0.9)) ** 2
            cr.arc(8 + i * 5, H / 2 + 1 - 3 * hop, 1.4, 0, 2 * math.pi)
            cr.fill()

    # The clock stops when the recording does
    elapsed = (busy_at if busy_at is not None else time.monotonic()) - began
    cr.set_source_rgb(*FG)
    cr.select_font_face(FONT)
    cr.set_font_size(11)
    text = clock(elapsed)
    extents = cr.text_extents(text)
    cr.move_to(24 + (W - 30 - extents.x_advance) / 2, H / 2 + 4)
    cr.show_text(text)


def tick(area):
    global level, last_size, last_grew
    if busy_at is None:
        level = max(max(read_level(w) for w in WAVS), level * 0.85)
        # Close if the recording stopped without telling us, say the script crashed
        try:
            size = os.path.getsize(WAVS[0])
        except OSError:
            size = 0
        now = time.monotonic()
        if size != last_size:
            last_size, last_grew = size, now
        elif now - last_grew > 15:
            os._exit(0)
    area.queue_draw()
    return True


def busy():
    global busy_at
    if busy_at is None:
        busy_at = time.monotonic()
    return True


def done():
    global done_at
    if done_at is None and start is not None:
        done_at = time.monotonic() - start
    return True


win = Gtk.Window()
win.set_app_paintable(True)
win.set_visual(win.get_screen().get_rgba_visual())
GtkLayerShell.init_for_window(win)
GtkLayerShell.set_namespace(win, "notetaker")
GtkLayerShell.set_layer(win, GtkLayerShell.Layer.OVERLAY)
# Bottom left, out of the way of the dictation pill in the middle
GtkLayerShell.set_anchor(win, GtkLayerShell.Edge.BOTTOM, True)
GtkLayerShell.set_anchor(win, GtkLayerShell.Edge.LEFT, True)
GtkLayerShell.set_margin(win, GtkLayerShell.Edge.BOTTOM, 10)
GtkLayerShell.set_margin(win, GtkLayerShell.Edge.LEFT, 10)
win.set_size_request(W, H)

area = Gtk.DrawingArea()
area.connect("draw", draw)
win.add(area)
win.show_all()
win.input_shape_combine_region(cairo.Region())  # clicks pass through

GLib.timeout_add(33, tick, area)
GLibUnix.signal_add(GLib.PRIORITY_DEFAULT, signal.SIGUSR1, busy)
GLibUnix.signal_add(GLib.PRIORITY_DEFAULT, signal.SIGUSR2, done)
GLibUnix.signal_add(GLib.PRIORITY_DEFAULT, signal.SIGTERM, lambda: os._exit(0))
Gtk.main()
