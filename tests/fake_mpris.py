"""A fake MPRIS media player for tests/test-mpris-bus.sh. Never a real player.

Run it only on a private bus (dbus-run-session): it owns
org.mpris.MediaPlayer2.NAME and serves org.mpris.MediaPlayer2 and
org.mpris.MediaPlayer2.Player with the metadata given on the command line.
Control methods (PlayPause, Next, ...) are appended to --log, one per line.
--hang makes every call block, like a player whose main loop is stuck.

Needs PyGObject (python3-gi), which talks D-Bus through GLib's Gio.
"""

import argparse
import os
import sys
import time

import gi

gi.require_version("Gio", "2.0")
gi.require_version("GLib", "2.0")
from gi.repository import Gio, GLib  # noqa: E402

XML = """
<node>
  <interface name="org.mpris.MediaPlayer2">
    <method name="Raise"/>
    <method name="Quit"/>
    <property name="Identity" type="s" access="read"/>
    <property name="CanQuit" type="b" access="read"/>
    <property name="CanRaise" type="b" access="read"/>
    <property name="HasTrackList" type="b" access="read"/>
    <property name="SupportedUriSchemes" type="as" access="read"/>
    <property name="SupportedMimeTypes" type="as" access="read"/>
  </interface>
  <interface name="org.mpris.MediaPlayer2.Player">
    <method name="Next"/>
    <method name="Previous"/>
    <method name="Pause"/>
    <method name="PlayPause"/>
    <method name="Stop"/>
    <method name="Play"/>
    <method name="Seek"><arg direction="in" type="x" name="Offset"/></method>
    <method name="SetPosition">
      <arg direction="in" type="o" name="TrackId"/><arg direction="in" type="x" name="Position"/>
    </method>
    <method name="OpenUri"><arg direction="in" type="s" name="Uri"/></method>
    <property name="PlaybackStatus" type="s" access="read"/>
    <property name="Rate" type="d" access="readwrite"/>
    <property name="Metadata" type="a{sv}" access="read"/>
    <property name="Volume" type="d" access="readwrite"/>
    <property name="Position" type="x" access="read"/>
    <property name="MinimumRate" type="d" access="read"/>
    <property name="MaximumRate" type="d" access="read"/>
    <property name="CanGoNext" type="b" access="read"/>
    <property name="CanGoPrevious" type="b" access="read"/>
    <property name="CanPlay" type="b" access="read"/>
    <property name="CanPause" type="b" access="read"/>
    <property name="CanSeek" type="b" access="read"/>
    <property name="CanControl" type="b" access="read"/>
  </interface>
</node>
"""


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("name")
    parser.add_argument("--title", default="")
    parser.add_argument("--artist", action="append", default=[])
    parser.add_argument("--status", default="Playing")
    parser.add_argument("--log", default=os.devnull)
    parser.add_argument("--ready", help="file to create once the name is owned")
    parser.add_argument("--hang", action="store_true")
    args = parser.parse_args()

    metadata = {"mpris:trackid": GLib.Variant("o", "/org/mpris/MediaPlayer2/Track/1")}
    if args.title:
        metadata["xesam:title"] = GLib.Variant("s", args.title)
    if args.artist:
        metadata["xesam:artist"] = GLib.Variant("as", args.artist)
    status = args.status

    props = {
        "org.mpris.MediaPlayer2": {
            "Identity": GLib.Variant("s", args.name), "CanQuit": GLib.Variant("b", False),
            "CanRaise": GLib.Variant("b", False), "HasTrackList": GLib.Variant("b", False),
            "SupportedUriSchemes": GLib.Variant("as", []), "SupportedMimeTypes": GLib.Variant("as", []),
        },
        "org.mpris.MediaPlayer2.Player": {
            "Rate": GLib.Variant("d", 1.0), "Volume": GLib.Variant("d", 1.0),
            "Position": GLib.Variant("x", 0), "MinimumRate": GLib.Variant("d", 1.0),
            "MaximumRate": GLib.Variant("d", 1.0), "CanGoNext": GLib.Variant("b", True),
            "CanGoPrevious": GLib.Variant("b", True), "CanPlay": GLib.Variant("b", True),
            "CanPause": GLib.Variant("b", True), "CanSeek": GLib.Variant("b", False),
            "CanControl": GLib.Variant("b", True),
        },
    }

    def get_property(_conn, _sender, _path, interface, prop):
        if args.hang:
            time.sleep(3600)
        if prop == "PlaybackStatus":
            return GLib.Variant("s", status)
        if prop == "Metadata":
            return GLib.Variant("a{sv}", metadata)
        return props[interface][prop]

    def call_method(_conn, _sender, _path, _interface, method, _params, invocation):
        if args.hang:
            time.sleep(3600)
        with open(args.log, "a") as log:
            log.write("%s %s\n" % (args.name, method))
        invocation.return_value(None)

    node = Gio.DBusNodeInfo.new_for_xml(XML)
    bus = Gio.bus_get_sync(Gio.BusType.SESSION, None)
    for interface in node.interfaces:
        bus.register_object("/org/mpris/MediaPlayer2", interface, call_method, get_property, None)

    loop = GLib.MainLoop()

    def acquired(*_):
        if args.ready:
            open(args.ready, "w").close()

    Gio.bus_own_name_on_connection(bus, "org.mpris.MediaPlayer2." + args.name,
                                   Gio.BusNameOwnerFlags.NONE, acquired, lambda *_: loop.quit())
    loop.run()


if __name__ == "__main__":
    sys.exit(main())
