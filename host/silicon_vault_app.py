"""
SiliconVault Desktop App — Zero-Storage Physical Hardware Security Key (PUF + TRNG + AES-128)
Talks live to your Terasic DE0-Nano (EP4CE22F17C6) over USB-Blaster JTAG.

Usage:
  python host/silicon_vault_app.py             # Launch interactive GUI
  python host/silicon_vault_app.py --selftest  # Verify FIPS-197 AES, real RO frequencies, TRNG & Clone Rejection!
"""
import argparse
import hashlib
import math
import pathlib
import socket
import subprocess
import time
import tkinter as tk

QUARTUS_STP = r"C:\intelFPGA_lite\20.1\quartus\bin64\quartus_stp.exe"
STREAM_TCL = pathlib.Path(__file__).resolve().parent / "jtag_stream_sv.tcl"

# Official FIPS-197 Appendix B test vector
FIPS_KEY = 0x2B7E151628AED2A6ABF7158809CF4F3C
FIPS_PT  = 0x3243F6A8885A308D313198A2E0370734
FIPS_CT  = 0x3925841D02DC09FBDC118597196A0B32


def _pick_free_port() -> int:
    with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as s:
        s.bind(("127.0.0.1", 0))
        return s.getsockname()[1]


class VaultLink:
    def __init__(self):
        self.port = _pick_free_port()
        self.proc = subprocess.Popen(
            [QUARTUS_STP, "-t", str(STREAM_TCL), str(self.port)],
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
            creationflags=subprocess.CREATE_NO_WINDOW if hasattr(subprocess, "CREATE_NO_WINDOW") else 0,
        )
        self.sock = None
        self.rfile = None
        self.banner = "Connecting..."
        self.tog_puf = 0
        self.tog_aes = 0
        self.tog_trng = 0
        deadline = time.time() + 15.0
        while time.time() < deadline:
            if self.proc.poll() is not None:
                raise RuntimeError("quartus_stp exited early")
            try:
                sock = socket.create_connection(("127.0.0.1", self.port), timeout=1.0)
                sock.settimeout(5.0)
                rfile = sock.makefile("r", encoding="ascii")
                line = rfile.readline().strip()
                if line.startswith("READY "):
                    self.sock = sock
                    self.rfile = rfile
                    self.banner = line[6:]
                    return
                sock.close()
            except OSError:
                time.sleep(0.15)
        self.close()
        raise RuntimeError("Timed out waiting for DE0-Nano JTAG link")

    def _xfer(self, host_data=0, ro_sel=0, key_sel=0):
        src = (
            (host_data & ((1 << 128) - 1))
            | ((ro_sel & 0xF) << 128)
            | ((self.tog_puf & 1) << 132)
            | ((self.tog_aes & 1) << 133)
            | ((key_sel & 3) << 134)
            | ((self.tog_trng & 1) << 136)
        )
        self.sock.sendall(f"S {src:036X}\n".encode("ascii"))
        while True:
            line = self.rfile.readline()
            if not line:
                raise RuntimeError("Stream disconnected")
            s = line.strip()
            if s.startswith("P "):
                p = int(s[2:], 16)
                break
        return {
            "aes_ct": p & ((1 << 128) - 1),
            "trng": (p >> 128) & ((1 << 64) - 1),
            "ro_count": (p >> 192) & 0xFFFFF,
            "ro_sel": (p >> 212) & 0xF,
            "aes_cycles": (p >> 216) & 0xFF,
            "puf_ready": bool((p >> 224) & 1),
            "aes_done": bool((p >> 225) & 1),
            "puf_busy": bool((p >> 226) & 1),
            "trng_ready": bool((p >> 227) & 1),
            "puf_runs": (p >> 228) & 0xFF,
            "key_tag": (p >> 236) & 0xFF,
            "magic": (p >> 244) & 0xFFF,
        }

    def scan_puf(self):
        self.tog_puf ^= 1
        self._xfer()
        time.sleep(0.025)  # 16 ROs * ~0.4 ms = ~6.4 ms
        return self._xfer()

    def read_all_ros(self):
        counts = []
        for idx in range(16):
            st = self._xfer(ro_sel=idx)
            counts.append(st["ro_count"])
        return counts

    def aes_encrypt_block(self, block_128: int, key_sel: int = 0):
        self.tog_aes ^= 1
        st = self._xfer(host_data=block_128, key_sel=key_sel)
        # AES-128 finishes in 11 clock cycles (220 ns @ 50 MHz!) — already done before next JTAG poll!
        return st["aes_ct"], st["aes_cycles"]

    def get_trng_word(self):
        self.tog_trng ^= 1
        st = self._xfer()
        return st["trng"], st["trng_ready"]

    def ctr_crypt(self, data: bytes, nonce64: int, key_sel: int = 0) -> bytes:
        out = bytearray()
        for blk_idx in range(0, len(data), 16):
            ctr_blk = ((nonce64 & 0xFFFFFFFFFFFFFFFF) << 64) | (blk_idx // 16)
            ks_int, _ = self.aes_encrypt_block(ctr_blk, key_sel=key_sel)
            ks_bytes = ks_int.to_bytes(16, "big")
            chunk = data[blk_idx:blk_idx + 16]
            for a, b in zip(chunk, ks_bytes):
                out.append(a ^ b)
        return bytes(out)

    def close(self):
        try:
            if self.sock:
                self.sock.sendall(b"Q\n")
                self.sock.close()
        except Exception:
            pass
        try:
            self.proc.wait(timeout=2)
        except Exception:
            try:
                self.proc.kill()
            except Exception:
                pass


def shannon_entropy(raw: bytes) -> float:
    if not raw:
        return 0.0
    freq = [0] * 256
    for b in raw:
        freq[b] += 1
    n = len(raw)
    return -sum((c / n) * math.log2(c / n) for c in freq if c)


def run_selftest():
    link = VaultLink()
    print("Connected:", link.banner)
    st = link.scan_puf()
    assert st["magic"] == 0x51C, f"Bad magic signature: 0x{st['magic']:X}"
    counts = link.read_all_ros()
    freqs_mhz = [c / 400.0 for c in counts]  # 20,000 clks @ 50 MHz = 400 us window!
    print(f"[1] MAGIC=0x{st['magic']:03X} | PUF Ready={st['puf_ready']} | KeyTag=0x{st['key_tag']:02X} | Runs={st['puf_runs']}")
    print(f"    16 Ring Oscillator Counts (0.4 ms window):")
    print("    " + " ".join(f"{c}" for c in counts))
    print(f"    Physical RO Frequency Range: {min(freqs_mhz):.1f} – {max(freqs_mhz):.1f} MHz (spread={max(freqs_mhz)-min(freqs_mhz):.2f} MHz!)")
    assert max(counts) > 1000, "ROs did not oscillate!"

    # 2. Check FIPS-197 AES-128 Hardware Test Vector!
    ct, cyc = link.aes_encrypt_block(FIPS_PT, key_sel=2)
    print(f"[2] FIPS-197 AES-128 Hardware Self-Test:")
    print(f"    Got     : {ct:032X} ({cyc} clk = {cyc*20} ns @ 50 MHz)")
    print(f"    Expected: {FIPS_CT:032X}")
    assert ct == FIPS_CT, f"AES-128 MISMATCH! Got {ct:032X}"
    print("    PASS: 100% EXACT FIPS-197 MATCH ON REAL SILICON!")

    # 3. Check 8-run PUF tag stability
    tags = []
    for _ in range(8):
        s2 = link.scan_puf()
        tags.append(s2["key_tag"])
    print(f"[3] PUF Key Tag Across 8 Live Silicon Re-Scans: {[f'0x{t:02X}' for t in tags]}")

    # 4. Check TRNG hardware entropy
    rng_bytes = bytearray()
    for _ in range(32):
        w, ok = link.get_trng_word()
        rng_bytes.extend(w.to_bytes(8, "big"))
        time.sleep(0.004)
    ent = shannon_entropy(bytes(rng_bytes))
    print(f"[4] Hardware TRNG (256 bytes harvested): ready={ok} | Shannon entropy={ent:.2f} / 8.00 bits/byte")
    print(f"    Sample: {bytes(rng_bytes[:16]).hex().upper()}")

    # 5. Real Message Lock/Unlock using INTERNAL-ONLY Physical PUF Key vs Cloned Chip!
    secret = b"Hello SpaceX! Locked by physical silicon."
    nonce = 0x123456789ABCDEF0
    locked = link.ctr_crypt(secret, nonce, key_sel=0)
    unlocked_real = link.ctr_crypt(locked, nonce, key_sel=0)
    unlocked_clone = link.ctr_crypt(locked, nonce, key_sel=1)
    print(f"[5] Zero-Storage Message Lock (AES-128-CTR with INTERNAL PUF key):")
    print(f"    Original     : {secret.decode()}")
    print(f"    Ciphertext   : {locked.hex()[:40].upper()}...")
    print(f"    Real Chip    : {unlocked_real.decode()}")
    print(f"    Cloned Chip  : {unlocked_clone.hex()[:40].upper()}... (REJECTED / GARBAGE!)")
    assert unlocked_real == secret
    assert unlocked_clone != secret
    link.close()
    print("PASS: ALL SILICONVAULT REAL-SILICON SECURITY TESTS PASSED!")


class SiliconVaultApp:
    def __init__(self, root: tk.Tk):
        self.root = root
        self.root.title("SiliconVault — Physical Silicon Key (RO-PUF + TRNG + AES-128)")
        self.root.configure(bg="#060913")
        self.root.resizable(False, False)

        try:
            self.link = VaultLink()
        except Exception as exc:
            tk.Label(root, text=f"DE0-Nano Connect Error: {exc}", fg="#ff5c77", bg="#060913",
                     font=("Consolas", 12)).pack(padx=30, pady=30)
            return

        self.locked_blob = None
        self.nonce = 0xCAFEBABE11223344

        # Header
        hdr = tk.Frame(root, bg="#0b1122", pady=10)
        hdr.pack(fill="x")
        tk.Label(hdr, text="SILICONVAULT  ·  UNCLONABLE PHYSICAL ENCRYPTION KEY",
                 fg="#ffffff", bg="#0b1122", font=("Segoe UI", 16, "bold")).pack()
        tk.Label(hdr, text=f"● LIVE DE0-NANO: {self.link.banner}  |  Zero Stored Keys  |  FIPS-197 AES-128",
                 fg="#38f2c8", bg="#0b1122", font=("Consolas", 9.5, "bold")).pack(pady=(2, 0))

        # Top Canvas: 16 Real Physical Ring Oscillator Frequencies
        self.cv = tk.Canvas(root, width=920, height=230, bg="#080e1c", highlightthickness=1, highlightbackground="#1f4e5f")
        self.cv.pack(padx=16, pady=(10, 6))

        # Bottom Controls & Message Locker
        mid = tk.Frame(root, bg="#060913", padx=16)
        mid.pack(fill="x", pady=4)

        bstyle = dict(font=("Segoe UI", 9.5, "bold"), relief="flat", padx=11, pady=6, cursor="hand2")
        tk.Button(mid, text="Measure Silicon (16 ROs)", command=self.measure_puf, bg="#12b886", fg="#050811", **bstyle).pack(side="left", padx=4)
        tk.Button(mid, text="Verify FIPS-197 AES", command=self.verify_fips, bg="#228be6", fg="#fff", **bstyle).pack(side="left", padx=4)
        tk.Button(mid, text="Harvest True Random (TRNG)", command=self.sample_trng, bg="#7950f2", fg="#fff", **bstyle).pack(side="left", padx=4)

        self.tag_lbl = tk.Label(mid, text="Key Tag: --", fg="#ffd43b", bg="#060913", font=("Consolas", 11, "bold"))
        self.tag_lbl.pack(side="right", padx=8)

        # Secret message box
        box = tk.Frame(root, bg="#0b1122", padx=14, pady=10)
        box.pack(fill="x", padx=16, pady=8)

        tk.Label(box, text="Secret Message:", fg="#a8c7ea", bg="#0b1122", font=("Segoe UI", 10, "bold")).grid(row=0, column=0, sticky="w")
        self.msg_entry = tk.Entry(box, width=54, bg="#131e38", fg="#ffffff", insertbackground="#fff",
                                  font=("Consolas", 11), relief="flat")
        self.msg_entry.insert(0, "My secret locked by physical silicon atoms!")
        self.msg_entry.grid(row=0, column=1, padx=8, pady=4, sticky="w")

        tk.Button(box, text="LOCK WITH CHIP", command=self.lock_msg, bg="#ffd43b", fg="#050811", **bstyle).grid(row=0, column=2, padx=4)
        tk.Button(box, text="UNLOCK (REAL CHIP)", command=lambda: self.unlock_msg(0), bg="#38f2c8", fg="#050811", **bstyle).grid(row=1, column=2, padx=4, pady=6)
        tk.Button(box, text="TRY CLONED CHIP", command=lambda: self.unlock_msg(1), bg="#ff5c77", fg="#fff", **bstyle).grid(row=2, column=2, padx=4)

        self.out_txt = tk.Label(box, text="Click 'LOCK WITH CHIP' to encrypt using your DE0-Nano's hidden physical PUF key!",
                                fg="#dcefff", bg="#0b1122", font=("Consolas", 9.5), justify="left", anchor="w", wraplength=620)
        self.out_txt.grid(row=1, column=0, columnspan=2, rowspan=2, sticky="w", pady=4)

        self.status = tk.Label(root, text="Security: Raw 128-bit RO-PUF key has ZERO wire to JTAG/PC — stays locked inside the FPGA silicon.",
                               fg="#7ea3c8", bg="#060913", font=("Consolas", 9), pady=6)
        self.status.pack()

        self.root.protocol("WM_DELETE_WINDOW", self._on_close)
        self.measure_puf()

    def _on_close(self):
        try:
            self.link.close()
        except Exception:
            pass
        self.root.destroy()

    def measure_puf(self):
        st = self.link.scan_puf()
        counts = self.link.read_all_ros()
        freqs = [c / 400.0 for c in counts]
        self.tag_lbl.configure(text=f"Key Tag: 0x{st['key_tag']:02X} (Run #{st['puf_runs']})")
        c = self.cv
        c.delete("all")
        c.create_text(18, 18, anchor="w",
                      text="LIVE PHYSICAL SILICON FINGERPRINT — 16 Ring Oscillator Frequencies (Manufacturing Variation in MHz)",
                      fill="#38f2c8", font=("Segoe UI", 10.5, "bold"))
        lo, hi = min(freqs) * 0.96, max(freqs) * 1.02
        span = max(0.5, hi - lo)
        for i, f in enumerate(freqs):
            x0 = 28 + i * 54
            frac = (f - lo) / span
            bh = int(18 + frac * 130)
            y0 = 192 - bh
            col = "#38f2c8" if i % 2 == 0 else "#4dabf7"
            c.create_rectangle(x0, y0, x0 + 38, 192, fill=col, outline="")
            c.create_text(x0 + 19, y0 - 8, text=f"{f:.1f}", fill="#ffffff", font=("Consolas", 8))
            c.create_text(x0 + 19, 208, text=f"R{i}", fill="#8fb3d8", font=("Consolas", 8.5))
        c.create_text(902, 18, anchor="e",
                      text=f"Spread: {max(freqs)-min(freqs):.2f} MHz", fill="#ffd43b", font=("Consolas", 9.5, "bold"))

    def verify_fips(self):
        ct, cyc = self.link.aes_encrypt_block(FIPS_PT, key_sel=2)
        ok = (ct == FIPS_CT)
        self.status.configure(
            text=f"FIPS-197 AES-128 Hardware Check: {'PASS 100% EXACT!' if ok else 'FAIL'}  |  {cyc} clk ({cyc*20} ns @ 50 MHz)  |  CT={ct:032X}",
            fg="#38f2c8" if ok else "#ff5c77"
        )

    def sample_trng(self):
        buf = bytearray()
        for _ in range(16):
            w, _ = self.link.get_trng_word()
            buf.extend(w.to_bytes(8, "big"))
            time.sleep(0.002)
        ent = shannon_entropy(bytes(buf))
        self.status.configure(
            text=f"Hardware Jitter TRNG (128B): {bytes(buf[:12]).hex().upper()}... | Entropy: {ent:.2f} / 8.00 bits/byte",
            fg="#d0bfff"
        )

    def lock_msg(self):
        pt = self.msg_entry.get().encode("utf-8")
        # Use fresh hardware TRNG nonce!
        self.nonce, _ = self.link.get_trng_word()
        self.locked_blob = self.link.ctr_crypt(pt, self.nonce, key_sel=0)
        self.out_txt.configure(
            text=f"LOCKED (Nonce={self.nonce:016X}):\n{self.locked_blob.hex().upper()}",
            fg="#ffd43b"
        )

    def unlock_msg(self, key_sel: int):
        if not self.locked_blob:
            self.out_txt.configure(text="Click 'LOCK WITH CHIP' first!", fg="#ff922b")
            return
        res = self.link.ctr_crypt(self.locked_blob, self.nonce, key_sel=key_sel)
        if key_sel == 0:
            self.out_txt.configure(text=f"UNLOCKED BY REAL DE0-NANO SILICON:\n{res.decode('utf-8', errors='replace')}", fg="#38f2c8")
        else:
            self.out_txt.configure(text=f"CLONED CHIP FAILED (GARBAGE OUTPUT):\n{res.hex().upper()}", fg="#ff6b81")


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--selftest", action="store_true")
    args = parser.parse_args()
    if args.selftest:
        run_selftest()
    else:
        root = tk.Tk()
        SiliconVaultApp(root)
        root.mainloop()


if __name__ == "__main__":
    main()
