"""Simulated sensor: exercises prepare.py without hardware."""
import sys, struct; sys.path.insert(0, __file__.rsplit("/", 1)[0]); import prepare as P; from prepare import goodix, protocol, drv, usb
class Sim:
    fw = drv.TARGET_FIRMWARE; key = b"\1"*32; flash = b""; app_psk = False; fail_at = None; log = []; held = None
class Proto(protocol.USBProtocol):
    def __init__(s, *a): s.q=[]; s.first=True; s.device=s; s.gone=False; assert Sim.held is None, 'Resource busy'; Sim.held=s
    def disconnect(s, timeout=5): pass
    def read(s, size=0, timeout=5):
        if not s.q: raise usb.core.USBTimeoutError("t", -7, 110)
        return s.q.pop(0)
    def write(s, data, timeout=5):
        body = data[4:]; c = body[0]; n = struct.unpack("<H", body[1:3])[0]; pl = body[3:2+n]
        r=None; iap = Sim.fw==drv.IAP_FIRMWARE
        if c==0xa8: r=Sim.fw.encode()+b"\0"
        elif c==0xe4: r=b"\0"+struct.pack("<II",0xbb020001,32)+Sim.key
        elif c==0xa4: Sim.log.append("erase"); Sim.fw=drv.IAP_FIRMWARE; Sim.flash=b""; r=b"\1"
        elif c==0xe0:
            Sim.log.append("psk"); okk=iap or Sim.app_psk
            if okk: Sim.key=drv.PMK_HASH
            r=b"\0" if okk else b"\1"
        elif c==0xf0:
            assert iap; off,ln,_=struct.unpack("<III",pl[:12]); assert off==len(Sim.flash)
            if Sim.fail_at==off: Sim.fail_at=None; r=b"\0"
            else: Sim.flash+=pl[12:]; r=b"\1"
        elif c==0xf4: r=b"\1" if Sim.flash==open(P.FW,"rb").read() else b"\0"
        elif c==0xa2: Sim.fw=drv.TARGET_FIRMWARE; s.gone=True
        else: raise AssertionError(hex(c))
        if not s.first: s.q.append(goodix.encode_message_pack(goodix.encode_message_protocol(bytes([c,3]),0xb0)))
        s.first=False
        if r is not None: s.q.append(goodix.encode_message_pack(goodix.encode_message_protocol(r,c)))
protocol.USBProtocol=Proto
def rel(d):
    Sim.held=None
    if d.gone: raise usb.core.USBError('No such device', -4, 19)
usb.util.dispose_resources=rel
P.time.sleep=lambda s: None
def case(name, want, **k):
    Sim.fw,Sim.key,Sim.flash,Sim.app_psk,Sim.fail_at,Sim.log=drv.TARGET_FIRMWARE,b"\1"*32,b"",False,None,[]
    Sim.held=None; P.current=None
    for a,b in k.items(): setattr(Sim,a,b)
    P.main("prepare"); good = Sim.fw==drv.TARGET_FIRMWARE and Sim.key==drv.PMK_HASH and Sim.log==want
    print("SIM", name, "PASS" if good else f"FAIL {Sim.log}", file=sys.stderr); assert good
case("key accepted without erase", ["psk"], app_psk=True)
case("full reflash", ["psk","erase","psk"])
case("write error mid-flash is retried", ["psk","erase","psk","erase"], fail_at=2560)
case("resume from bootloader", ["psk"], fw=drv.IAP_FIRMWARE)
case("already prepared", [], key=drv.PMK_HASH)
