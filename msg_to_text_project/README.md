# msg-to-text — read Outlook `.msg` emails as plain text on macOS (no Outlook)

Open Microsoft Outlook `.msg` email files as **plain text** on macOS, three different
ways, **without opening Microsoft Outlook** and **without writing anything to disk**.

- **Right-click** a `.msg` → *Open .msg as Text*
- **Double-click** a `.msg` → opens as text (it's the default app for `.msg`)
- **Spacebar** on a `.msg` → text preview in Quick Look

Everything is native (Python 3 + AppleScript + a Swift Quick Look extension), free,
and uses no third-party libraries or tools.

> Built and tested on **macOS 26.5.1** (Apple Silicon). Outlook is installed on this
> machine but intentionally bypassed — these tools never launch it.

---

## The three ways to open a `.msg` as text

### 1. Right-click → "Open .msg as Text"

1. In Finder, **right-click** (or Control-click) a `.msg` file.
2. Choose **Quick Actions → Open .msg as Text**
   (on some setups it appears directly in the menu, without the *Quick Actions* submenu).
3. The email opens as plain text in **TextEdit**.

The menu item only appears for `.msg` files, so it won't clutter other files' menus.

*Implemented as a Finder Quick Action (a macOS Service) at
`~/Library/Services/Open .msg as Text.workflow`.*

---

### 2. Double-click → opens as text

Just **double-click** any `.msg` file. It opens as plain text in TextEdit.

This works because a small app, **`Open MSG as Text.app`**, is registered as the
**default application** for the `.msg` type. All `.msg` files show that app's icon in
Finder and route through it when opened.

- **First time only:** macOS shows a one-time prompt —
  *"Open MSG as Text" wants to control TextEdit.* Click **OK**. It never asks again.
- **To switch the default back to Outlook** (or anything else): right-click a `.msg` →
  **Get Info** → **Open with** → pick the app → **Change All…**

*Implemented as an AppleScript app at `~/Applications/Open MSG as Text.app`, set as the
default handler for the UTI `com.microsoft.outlook.msg`.*

---

### 3. Spacebar → text preview in Quick Look

1. In Finder, **click a `.msg` once** to select it.
2. Press the **spacebar**.
3. Quick Look shows the email as plain text — no app opens, nothing is saved.

*Implemented as a modern Quick Look Preview Extension (`MsgQuickLook.appex`) embedded in
`Open MSG as Text.app`. The parser is re-implemented in Swift because Quick Look
extensions run sandboxed and can't call the Python script.*

> **Note on signing (important):** the extension is **ad-hoc signed** (free, no Apple
> account). macOS *sometimes* refuses to load ad-hoc-signed extensions. If the spacebar
> preview shows a blank window or just the envelope icon instead of text, re-sign it with
> a **free** Apple Development certificate — see
> [Troubleshooting → Quick Look preview doesn't show text](#quick-look-preview-doesnt-show-text).

---

## How it works

All three entry points ultimately do the same thing: **parse the `.msg` and show plain
text**. A `.msg` file is an OLE / Compound File Binary (the old Office container). Inside
are named streams; the email fields live in streams like `__substg1.0_0037001F` (Subject),
`__substg1.0_1000001F` (plain-text body), `__substg1.0_0C1A001F` (sender), etc. The parser
walks the compound-file structure (FAT / mini-FAT / directory), reads those streams, and
formats them as:

```
From:    <sender name> <email>
To:      <recipients>
Cc:      <recipients>
Date:    <sent date>
Subject: <subject>

----------------------------------------------------------------------

<plain-text body>          (falls back to HTML-stripped text if needed)
```

### Components

| Component | Path (installed) | Role |
|---|---|---|
| **Parser (Python)** | `~/.local/bin/msg-to-text.py` | Parses `.msg` → text; opens it as a new **untitled in-memory TextEdit** window (nothing saved to disk). Used by #1 and #2. |
| **Quick Action** | `~/Library/Services/Open .msg as Text.workflow` | Right-click menu item; runs the parser. |
| **Default-handler app** | `~/Applications/Open MSG as Text.app` | Catches double-clicks; runs the parser. Also hosts the Quick Look extension. |
| **Quick Look extension** | `…/Open MSG as Text.app/Contents/PlugIns/MsgQuickLook.appex` | Swift port of the parser; renders the spacebar preview. |

```
                 .msg file
                    │
   ┌────────────────┼──────────────────┐
   │                │                  │
 right-click     double-click       spacebar
   │                │                  │
 Quick Action   Default app        Quick Look ext
   │                │              (MsgQuickLook.appex)
   └──────┬─────────┘                  │
          ▼                            ▼
   msg-to-text.py  ───►  TextEdit   Swift parser ─► QL panel
   (opens in-memory)     (in-memory)  (MsgParser.swift)
```

### Privacy / no files on disk

The Python path opens the text as an **untitled TextEdit document held in memory**
(via `osascript … make new document with properties {text:…}`). Nothing is written to
disk unless you press ⌘S yourself. The Quick Look preview likewise renders in memory. A
tiny temp-file fallback exists **only** for emails larger than the OS argument limit
(~1 MB of text), and it's written owner-only (`0600`).

---

## Repository layout

```
msg_to_text_project/
├── README.md
├── install.sh                     # rebuilds/installs everything
├── uninstall.sh                   # removes everything
└── src/
    ├── msg-to-text.py             # the .msg → text parser (Python 3, stdlib only)
    ├── set-default-handler.py     # sets the default .msg app via LaunchServices
    ├── app/
    │   └── open-msg-as-text.applescript
    ├── quick-action/
    │   ├── Info.plist             # the Service definition
    │   └── document.wflow         # the Automator workflow (runs the parser)
    └── quicklook-extension/
        ├── MsgParser.swift        # Swift port of the parser
        ├── PreviewViewController.swift
        ├── Info.plist             # NSExtension declaration
        └── entitlements.plist     # app-sandbox
```

---

## Install / reinstall

From the project folder:

```bash
./install.sh
```

This will:

1. Install the parser to `~/.local/bin/msg-to-text.py`.
2. Install the right-click Quick Action.
3. Build `Open MSG as Text.app`, register it, and set it as the default for `.msg`.
4. Build + sign + register the Quick Look extension.

**Requirements:** macOS with Xcode Command Line Tools (`xcode-select --install`) — that
provides `python3`, `swiftc`, and `codesign`. No paid Apple account needed.

After installing, if Finder still shows old icons/menus, run `killall Finder`.

---

## Uninstall

```bash
./uninstall.sh
```

Removes the parser, the Quick Action, the app (and its embedded extension), resets Quick
Look, and unregisters the extension. It does **not** re-assign the default `.msg` app — if
you want Outlook (or anything else) back as the default, use Finder → Get Info →
Open with → Change All on any `.msg`.

---

## Troubleshooting

### The right-click item or new icon doesn't show up
Run `killall Finder` (harmless — just relaunches Finder), then try again. Services can also
be re-scanned with `/System/Library/CoreServices/pbs -flush`.

### First double-click does nothing / asks about TextEdit
The one-time prompt *"Open MSG as Text" wants to control TextEdit* must be approved. Click
**OK**. If you accidentally denied it: **System Settings → Privacy & Security → Automation**,
find **Open MSG as Text**, enable **TextEdit**.

### Quick Look preview doesn't show text
macOS refused to load the **ad-hoc-signed** extension. Re-sign it with a **free** Apple
Development certificate (no paid membership):

1. **Xcode → Settings → Accounts → ＋**, sign in with any Apple ID.
   This creates an "Apple Development" certificate (free).
2. Find its name: `security find-identity -v -p codesigning`
3. Re-sign the extension and app with that identity, e.g.:
   ```bash
   APP="$HOME/Applications/Open MSG as Text.app"
   ID="Apple Development: your@appleid (XXXXXXXXXX)"
   codesign --force --sign "$ID" --entitlements src/quicklook-extension/entitlements.plist \
     "$APP/Contents/PlugIns/MsgQuickLook.appex"
   codesign --force --sign "$ID" "$APP"
   pluginkit -a "$APP/Contents/PlugIns/MsgQuickLook.appex"
   qlmanage -r && qlmanage -r cache && killall -9 quicklookd 2>/dev/null || true
   ```
4. Select a `.msg` and press spacebar again.

### Change the default app for `.msg` back to Outlook
Right-click a `.msg` → **Get Info** → **Open with** → **Microsoft Outlook** → **Change All…**

### Attachments
Not extracted — this tool shows the email **body and headers** as plain text only.
```
