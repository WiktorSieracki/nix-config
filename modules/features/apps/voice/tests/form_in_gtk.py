"""A small window for windows_in_sway.py: a button, a field and a password."""

import gi

gi.require_version("Gtk", "3.0")
from gi.repository import Gtk  # noqa: E402

window = Gtk.Window(title="form")
box = Gtk.Box(orientation=Gtk.Orientation.VERTICAL)
button, off = Gtk.Button(label="Press me"), Gtk.Button(label="Not now", sensitive=False)
field, secret, said = Gtk.Entry(), Gtk.Entry(visibility=False, text="hunter2"), Gtk.Label(label="nothing yet")
field.get_accessible().set_name("Name")
button.connect("clicked", lambda *_: said.set_text("pressed"))
field.connect("changed", lambda *_: said.set_text(f"typed {field.get_text()}"))
for part in (button, off, field, secret, said):
    box.add(part)
window.add(box)
window.connect("destroy", Gtk.main_quit)
window.show_all()
Gtk.main()
