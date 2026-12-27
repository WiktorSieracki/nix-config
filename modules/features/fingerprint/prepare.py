"""One-time preparation of the Goodix 27c6:538d: known (zero) key + stock firmware.

Modes: status  - read only
       prepare - try the key alone first; erase and reflash only if refused
Built on goodix-fp-dump. The sensor drops the ACK of the first command of a
session, so every session starts with throw-away version queries.
"""
import hashlib, os, re, signal, sys, time
DUMP = os.environ["GOODIX_FP_DUMP"]
os.chdir(DUMP); sys.path.insert(0, DUMP)
import usb
import goodix, protocol
import driver_53xd as drv

SHA = "0f28f8f52860afea86bd56d869cd7f4fe41ba943edd1d56100113e94ecfd6c0d"
FW = f"firmware/53xd/{drv.TARGET_FIRMWARE}.bin"

current = None

def connect():
    global current
    if current is not None:   # the old handle still claims the interface
        try: usb.util.dispose_resources(current.protocol.device)
        except usb.core.USBError: pass   # gone after a reset
        time.sleep(0.5)
    d = current = goodix.Device(0x538d, protocol.USBProtocol, 15)
    for _ in range(5):
        d.protocol.write(goodix.encode_message_pack(
            goodix.encode_message_protocol(b"\0\0", goodix.COMMAND_FIRMWARE_VERSION)))
        n = 0
        while True:
            try: d.protocol.read(timeout=0.4); n += 1
            except usb.core.USBTimeoutError: break
        if n == 2: return d
    raise SystemExit("sensor does not answer in sync; nothing was changed by this session")

def state(d):
    fw, ok = d.firmware_version(), drv.check_psk(d)
    print(f"== firmware {fw}, known key: {ok}"); return fw, ok

def flash(d):
    for attempt in range(3):
        try: drv.update_firmware(d); return
        except Exception as e:   # update_firmware erased again; still in bootloader
            print("flash attempt failed:", repr(e)); time.sleep(1); d = connect()
            if state(d)[0] != drv.IAP_FIRMWARE: raise
    raise SystemExit("STILL IN BOOTLOADER: run `prepare` again")

def main(mode):
    if hashlib.sha256(open(FW, "rb").read()).hexdigest() != SHA: raise SystemExit("bad firmware file")
    d = connect(); fw, ok = state(d)
    if mode == "status":
        d = connect(); state(d); return   # also proves that reconnecting works
    for s in (signal.SIGINT, signal.SIGTERM, signal.SIGHUP): signal.signal(s, signal.SIG_IGN)
    if fw == drv.TARGET_FIRMWARE and ok: print("already prepared"); return
    if fw == drv.TARGET_FIRMWARE:
        print("== trying to write the key without erasing")
        try: ok = drv.write_psk(d)
        except Exception as e: print("refused:", repr(e)); ok = False
        d = connect(); fw, ok = state(d)
        if ok: print("DONE without touching the firmware"); return
    if re.fullmatch(drv.VALID_FIRMWARE, fw):
        print("== erasing the application"); drv.erase_firmware(d); time.sleep(1)
        d = connect(); fw, ok = state(d)
    if fw != drv.IAP_FIRMWARE: raise SystemExit(f"unexpected bootloader {fw}: stopping")
    if not ok and not drv.write_psk(d): raise SystemExit("key refused in bootloader; run `prepare` again")
    flash(d); time.sleep(2)
    d = connect(); fw, ok = state(d)
    print("DONE" if fw == drv.TARGET_FIRMWARE and ok else "NOT DONE")

if __name__ == "__main__": main(sys.argv[1] if len(sys.argv) > 1 else "status")
