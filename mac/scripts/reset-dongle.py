#!/usr/bin/env python3
"""Reset a wedged Glisse dongle over USB, without unplugging it.

If Glisse says "Dongle on cu.usbmodemXXXX, waiting" and never reconnects, the dongle's
firmware may be hung so solidly that the app's own recovery (reopen port, pulse reset)
cannot reach it — it worked for days this way until a USB bus reset revived it in seconds.

A USB bus reset is the polite, software version of unplugging/replugging: the Mac drops
the device, the device re-enumerates, and the chip restarts. Pairings are kept.
With two dongles plugged in, both are reset (whichever is wedged comes back).

Usage:
    python3 mac/scripts/reset-dongle.py

Then wait about 10 seconds and check the Glisse menu: it should show the dongle
connected to the iPhone/iPad by itself. Glisse can stay open; if it does not pick the
dongle back up within half a minute, quit and reopen Glisse once.
"""

import ctypes
import sys
import time

LIBUSB_CANDIDATES = [
    "/opt/homebrew/lib/libusb-1.0.dylib",   # Apple Silicon, Homebrew
    "/usr/local/lib/libusb-1.0.dylib",      # Intel, Homebrew
    "libusb-1.0.dylib",
]

# The dongle: Espressif USB JTAG/serial debug unit (ESP32-S3/C3 boards).
VENDOR_ID = 0x303A
PRODUCT_ID = 0x1001


class DeviceDescriptor(ctypes.Structure):
    _fields_ = [
        ("bLength", ctypes.c_uint8), ("bDescriptorType", ctypes.c_uint8),
        ("bcdUSB", ctypes.c_uint16), ("bDeviceClass", ctypes.c_uint8),
        ("bDeviceSubClass", ctypes.c_uint8), ("bDeviceProtocol", ctypes.c_uint8),
        ("bMaxPacketSize0", ctypes.c_uint8), ("idVendor", ctypes.c_uint16),
        ("idProduct", ctypes.c_uint16), ("bcdDevice", ctypes.c_uint16),
        ("iManufacturer", ctypes.c_uint8), ("iProduct", ctypes.c_uint8),
        ("iSerialNumber", ctypes.c_uint8), ("iNumConfigurations", ctypes.c_uint8),
    ]


def load_libusb():
    for path in LIBUSB_CANDIDATES:
        try:
            return ctypes.CDLL(path)
        except OSError:
            continue
    print("🛠  libusb is missing. Install it once with:\n\n    brew install libusb\n")
    sys.exit(1)


def main():
    lib = load_libusb()
    lib.libusb_init.argtypes = [ctypes.POINTER(ctypes.c_void_p)]
    lib.libusb_get_device_list.argtypes = [
        ctypes.c_void_p, ctypes.POINTER(ctypes.POINTER(ctypes.c_void_p))]
    lib.libusb_get_device_list.restype = ctypes.c_int
    lib.libusb_get_device_descriptor.argtypes = [ctypes.c_void_p, ctypes.c_void_p]
    lib.libusb_open.argtypes = [ctypes.c_void_p, ctypes.POINTER(ctypes.c_void_p)]
    lib.libusb_get_string_descriptor_ascii.argtypes = [
        ctypes.c_void_p, ctypes.c_uint8, ctypes.c_char_p, ctypes.c_int]
    lib.libusb_get_string_descriptor_ascii.restype = ctypes.c_int
    lib.libusb_reset_device.argtypes = [ctypes.c_void_p]
    lib.libusb_close.argtypes = [ctypes.c_void_p]
    lib.libusb_free_device_list.argtypes = [ctypes.POINTER(ctypes.c_void_p), ctypes.c_int]
    lib.libusb_error_name.argtypes = [ctypes.c_int]
    lib.libusb_error_name.restype = ctypes.c_char_p

    def error_name(code):
        return lib.libusb_error_name(code).decode() if code < 0 else "ok"

    if lib.libusb_init(None) != 0:
        print("Could not start libusb.")
        return 1

    devices = ctypes.POINTER(ctypes.c_void_p)()
    count = lib.libusb_get_device_list(None, ctypes.byref(devices))

    def serial_of(handle, descriptor):
        buffer = ctypes.create_string_buffer(64)
        length = lib.libusb_get_string_descriptor_ascii(
            handle, descriptor.iSerialNumber, buffer, len(buffer))
        return buffer.value.decode() if length > 0 else "serial unknown"

    # Every matching dongle, not just the first: with two dongles plugged in,
    # the wedged one is not necessarily the first one enumerated.
    handles = []
    for i in range(count):
        descriptor = DeviceDescriptor()
        lib.libusb_get_device_descriptor(devices[i], ctypes.byref(descriptor))
        if descriptor.idVendor == VENDOR_ID and descriptor.idProduct == PRODUCT_ID:
            candidate = ctypes.c_void_p()
            result = lib.libusb_open(devices[i], ctypes.byref(candidate))
            if result == 0:
                handles.append((candidate, serial_of(candidate, descriptor)))
            else:
                print(f"Found a dongle but could not open it ({error_name(result)}).")
                print("Quit Glisse (menu bar icon → Quit Glisse), then run this again.")
    lib.libusb_free_device_list(devices, 1)

    if not handles:
        print("No Glisse dongle found. Is it plugged into this Mac?")
        return 1

    reset_ok = 0
    for handle, serial in handles:
        print(f"Resetting dongle {serial}…")
        result = lib.libusb_reset_device(handle)
        lib.libusb_close(handle)
        if result == 0:
            reset_ok += 1
        else:
            print(f"  failed ({error_name(result)})")
    lib.libusb_exit(None)
    if reset_ok == 0:
        print("Reset failed for every dongle. Last resort: unplug them, "
              "wait 5 seconds, plug them back in.")
        return 1

    print("Done. Wait about 10 seconds, then check the Glisse menu — "
          "it should show the dongles connected by themselves.")
    time.sleep(2)
    return 0


if __name__ == "__main__":
    sys.exit(main())
