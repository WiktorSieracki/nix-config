"""Plug in a virtual G502 HERO for as long as this process runs.

A uhid device gets the same HID name (bus, vendor, product) as the real mouse,
so the kernel makes a hidraw node for it and udev sees the same event.
It does not answer HID++, so the real ratbagd never lists it.
"""

import os
import struct

UHID_CREATE2 = 11
BUS_USB = 3
# A one-button mouse: enough for the kernel to accept the device.
DESCRIPTOR = bytes.fromhex(
    "05010902a1010901a100"  # mouse, pointer
    "05091901290115002501950175088102"  # button 1
    "05010930150026ff00750895018102"  # X axis
    "c0c0"
)

event = struct.pack(
    "=I128s64s64sHHIIII4096s",
    UHID_CREATE2,
    b"Logitech G502 HERO Gaming Mouse",
    b"",
    b"",
    len(DESCRIPTOR),
    BUS_USB,
    0x046D,
    0xC08B,
    0,
    0,
    DESCRIPTOR,
)

uhid = os.open("/dev/uhid", os.O_RDWR)
os.write(uhid, event)
while True:
    os.read(uhid, 4380)
