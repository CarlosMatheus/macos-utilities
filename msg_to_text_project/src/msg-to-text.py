#!/usr/bin/env python3
"""
msg-to-text.py  <file.msg>

Convert an Outlook .msg file to a plain-text .txt file (no third-party
libraries, no network). Extracts the main headers (From/To/Cc/Date/Subject)
and the plain-text body. Writes <name>.txt next to the source and prints its
path. Falls back to the system temp dir if the source folder isn't writable.
"""

import sys, os, struct, re, tempfile, subprocess
import html as htmllib
import datetime

ENDOFCHAIN = 0xFFFFFFFE
FREESECT   = 0xFFFFFFFF
NOSTREAM   = 0xFFFFFFFF


def parse_ole(path):
    with open(path, "rb") as f:
        data = f.read()
    if data[:8] != b"\xd0\xcf\x11\xe0\xa1\xb1\x1a\xe1":
        raise ValueError("not an OLE / .msg compound file")

    sector_size = 1 << struct.unpack_from("<H", data, 30)[0]   # 512 or 4096
    mini_size   = 1 << struct.unpack_from("<H", data, 32)[0]   # 64
    first_dir   = struct.unpack_from("<I", data, 48)[0]
    mini_cutoff = struct.unpack_from("<I", data, 56)[0]
    first_minifat = struct.unpack_from("<I", data, 60)[0]
    first_difat = struct.unpack_from("<I", data, 68)[0]
    num_difat   = struct.unpack_from("<I", data, 72)[0]
    per_sector  = sector_size // 4

    def sector(sid):
        off = (sid + 1) * sector_size
        return data[off:off + sector_size]

    # --- DIFAT -> list of FAT sector ids ---
    difat = list(struct.unpack_from("<109I", data, 76))
    sid, count = first_difat, 0
    while sid not in (ENDOFCHAIN, FREESECT) and count < num_difat:
        vals = struct.unpack_from("<%dI" % per_sector, sector(sid), 0)
        difat.extend(vals[:-1])
        sid = vals[-1]
        count += 1
    fat_sectors = [s for s in difat if s != FREESECT]

    # --- FAT ---
    fat = []
    for fs in fat_sectors:
        fat.extend(struct.unpack_from("<%dI" % per_sector, sector(fs), 0))

    def chain(start):
        out, sid, seen = [], start, set()
        while sid not in (ENDOFCHAIN, FREESECT) and sid < len(fat) and sid not in seen:
            seen.add(sid)
            out.append(sid)
            sid = fat[sid]
        return out

    def read_big(start, size):
        return b"".join(sector(s) for s in chain(start))[:size]

    # --- directory entries ---
    dir_bytes = read_big(first_dir, 0xFFFFFFFFFFFF)
    entries = []
    for i in range(0, len(dir_bytes) - 127, 128):
        e = dir_bytes[i:i + 128]
        name_len = struct.unpack_from("<H", e, 64)[0]
        name = e[:max(0, name_len - 2)].decode("utf-16-le", "ignore") if name_len >= 2 else ""
        if sector_size == 512:
            size = struct.unpack_from("<I", e, 120)[0]
        else:
            size = struct.unpack_from("<Q", e, 120)[0]
        entries.append({
            "name":  name,
            "type":  e[66],
            "start": struct.unpack_from("<I", e, 116)[0],
            "size":  size,
            "left":  struct.unpack_from("<I", e, 68)[0],
            "right": struct.unpack_from("<I", e, 72)[0],
            "child": struct.unpack_from("<I", e, 76)[0],
        })

    root = entries[0]
    mini_stream = read_big(root["start"], root["size"])

    minifat = []
    for s in chain(first_minifat):
        minifat.extend(struct.unpack_from("<%dI" % per_sector, sector(s), 0))

    def read_mini(start, size):
        out, sid, seen = b"", start, set()
        while sid not in (ENDOFCHAIN, FREESECT) and sid < len(minifat) and sid not in seen:
            seen.add(sid)
            out += mini_stream[sid * mini_size: sid * mini_size + mini_size]
            sid = minifat[sid]
        return out[:size]

    def read_entry(e):
        if e["size"] >= mini_cutoff:
            return read_big(e["start"], e["size"])
        return read_mini(e["start"], e["size"])

    # top-level children of root (do not descend into nested storages)
    top, stack, seen = [], [root["child"]], set()
    while stack:
        idx = stack.pop()
        if idx == NOSTREAM or idx >= len(entries) or idx in seen:
            continue
        seen.add(idx)
        e = entries[idx]
        top.append(e)
        stack.append(e["left"])
        stack.append(e["right"])

    return top, read_entry


def collect(top, read_entry):
    props, header_stream = {}, None
    for e in top:
        if e["type"] != 2:
            continue
        n = e["name"]
        if n.startswith("__substg1.0_"):
            props[n[len("__substg1.0_"):].upper()] = read_entry(e)
        elif n.startswith("__properties"):
            header_stream = read_entry(e)
    return props, header_stream


def dec(pid, props):
    b = props.get(pid + "001F")
    if b is not None:
        return b.decode("utf-16-le", "ignore").rstrip("\x00")
    b = props.get(pid + "001E")
    if b is not None:
        for enc in ("cp1252", "latin-1"):
            try:
                return b.decode(enc).rstrip("\x00")
            except Exception:
                pass
        return b.decode("latin-1", "ignore").rstrip("\x00")
    return ""


def html_to_text(html):
    html = re.sub(r"(?is)<(script|style).*?</\1>", "", html)
    html = re.sub(r"(?i)<br\s*/?>", "\n", html)
    html = re.sub(r"(?i)</p\s*>", "\n\n", html)
    html = re.sub(r"(?i)</(div|tr|li|h[1-6])\s*>", "\n", html)
    html = re.sub(r"(?s)<[^>]+>", "", html)
    text = htmllib.unescape(html)
    text = re.sub(r"[ \t]+\n", "\n", text)
    return re.sub(r"\n{3,}", "\n\n", text).strip()


def get_body(props):
    body = dec("1000", props)
    if body.strip():
        return body
    h = props.get("10130102") or props.get("1013001F") or props.get("1013001E")
    if h:
        for enc in ("utf-8", "cp1252", "latin-1"):
            try:
                return html_to_text(h.decode(enc))
            except Exception:
                pass
    return "(no plain-text body found in this message)"


def get_date(props, header_stream):
    hdr = dec("007D", props)
    if hdr:
        m = re.search(r"(?im)^Date:\s*(.+)$", hdr)
        if m:
            return m.group(1).strip()
    if header_stream:
        d, i = header_stream, 32
        while i + 16 <= len(d):
            ptype, pid = struct.unpack_from("<HH", d, i)
            if pid == 0x0039 and ptype == 0x0040:          # PidTagClientSubmitTime
                ft = struct.unpack_from("<Q", d, i + 8)[0]
                if ft:
                    try:
                        ts = ft / 10_000_000 - 11644473600
                        return datetime.datetime.utcfromtimestamp(ts).strftime(
                            "%a, %d %b %Y %H:%M:%S +0000")
                    except Exception:
                        pass
            i += 16
    return ""


def build_text(path):
    top, read_entry = parse_ole(path)
    props, header_stream = collect(top, read_entry)

    subject = dec("0037", props) or "(no subject)"
    name    = dec("0C1A", props)
    email   = dec("5D01", props) or dec("0C1F", props)
    to      = dec("0E04", props)
    cc      = dec("0E03", props)
    date    = get_date(props, header_stream)
    body    = get_body(props)

    frm = name
    if email and email.lower() != name.lower():
        frm = (frm + " <" + email + ">").strip()

    lines = []
    if frm:  lines.append("From:    " + frm)
    if to:   lines.append("To:      " + to)
    if cc:   lines.append("Cc:      " + cc)
    if date: lines.append("Date:    " + date)
    lines.append("Subject: " + subject)

    out = "\n".join(lines) + "\n\n" + ("-" * 70) + "\n\n" + body + "\n"
    return out.replace("\r\n", "\n").replace("\r", "\n")


# Open the text as a NEW UNTITLED TextEdit document held only in memory.
# Nothing is written to disk: the content lives in TextEdit's unsaved window
# until you choose to save it (or close and discard it).
APPLESCRIPT = '''on run argv
    set theText to item 1 of argv
    tell application "TextEdit"
        activate
        make new document with properties {text:theText}
    end tell
end run'''


def main():
    if len(sys.argv) < 2:
        sys.exit("usage: msg-to-text.py <file.msg>")
    src = sys.argv[1]
    try:
        text = build_text(src)
    except Exception as ex:
        text = "Could not read this .msg file as plain text.\n\nError: %r\n" % (ex,)

    try:
        # Pass the text as an argument (no temp file). subprocess bypasses the
        # shell, so there are no escaping issues and no disk involvement.
        subprocess.run(["/usr/bin/osascript", "-e", APPLESCRIPT, text], check=True)
    except Exception:
        # Only reached if the message is so large it exceeds the OS argument
        # limit (~1 MB of text). Last-resort private temp file (owner-only,
        # 0600) so we can still show something.
        tmp = os.path.join(tempfile.gettempdir(),
                           os.path.splitext(os.path.basename(src))[0] + ".txt")
        fd = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
        with os.fdopen(fd, "w", encoding="utf-8") as f:
            f.write(text)
        subprocess.run(["/usr/bin/open", "-e", tmp], check=False)


if __name__ == "__main__":
    main()
