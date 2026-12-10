# Agent Tabs

A small Windows app for opening [Claude Code](https://claude.com/claude-code) in your projects.
It lists your project folders; open one and Claude Code runs in a tab inside the launcher, either as a chat
that looks like the Claude app or in a terminal. Tabs can be split into side-by-side or stacked panes, one Claude
session per pane.

The window is laid out like an IDE: an activity bar on the left picks what the side bar shows (Projects,
Open sessions or Settings), sessions open as tabs in the editor area, and a status bar runs along the bottom.

## Requirements

- Windows 10 or 11
- Claude Code installed, with `claude` on your `PATH` (check by running `claude --version` in a terminal)
- Windows Terminal is optional; it's only used by the "External terminal" option

Windows PowerShell 5.1 and .NET Framework 4 are also needed. Both come with Windows, so there's nothing else to install.

## Build the exe

From the project folder, run:

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\build.ps1
```

This creates `dist\AgentTabs.exe`. The build uses the C# compiler that ships with Windows, so it needs no Visual Studio or SDK.

The exe is a single self-contained file with the launcher script embedded. When it runs, it copies the script to
`%LOCALAPPDATA%\AgentTabs` and starts it without a console window.

Rebuild after changing `AgentTabs.ps1`. The exe carries its own copy of the script, so it won't see your changes until it's rebuilt.

## Install on another machine

1. Copy `dist\AgentTabs.exe` anywhere, for example `C:\Tools`.
2. Double-click it. To pin it, right-click it and choose **Pin to Start** or **Pin to taskbar**.

The exe isn't code-signed, so the first time it runs Windows SmartScreen may say "Windows protected your PC".
Choose **More info**, then **Run anyway**.

## Run from source (without building)

Double-click `AgentTabs.vbs`. It starts the launcher with no console window flashing up.
`AgentTabs.bat` does the same, but briefly shows a console window. Keep it as a fallback, since Microsoft is
phasing out VBScript.

## Using it

The activity bar on the far left switches the side bar between three views. Clicking the view that's already
showing hides the side bar; **Ctrl+B** does the same. Drag the side bar's right edge to resize it.

- **Projects**: your project list, with a search box. The buttons in its header are:
  - **+** pins a single folder.
  - The **folder** button opens **Root folders**. Every subfolder of a root folder is listed as a project, and hidden projects can be brought back from there.
  - The **refresh** button rescans the root folders.
  - The **...** menu has the other actions, such as **Remove from list**, which hides a project.
- **Open sessions**: every open session, grouped by tab. Click one to go to it, or right-click it for the pane menu. The icon shows how many sessions are open.
- **Settings**: the options below, each with a short description.

In the Projects view:

- **Enter** (or **Open**) opens the selected project in a new tab.
- **Ctrl+Enter** (or **Open side by side**) opens the selected projects together in one split tab.
- The 5 most recently opened projects are listed first. A green dot marks a project with an open session.

The first tab, **Welcome**, has links for getting started, your recent projects and a list of keyboard shortcuts.
Each pane's header has buttons to split right or split down, and a **...** menu to pop the pane out into its own tab or move it into another tab.

### Chat view

With **Chat view** on (the default), sessions open as a chat like the Claude app: your messages in bubbles,
Claude's replies as formatted text with code blocks, and tool use folded into lines such as "Ran a command, edited
2 files" that you can click to see the details. When Claude needs permission, the chat shows a card with
**Allow**, **Always allow** and **Deny**; for a file edit it shows the change as a diff, with line numbers. When Claude asks you a question, the chat shows its options to pick
from (one or several, as the question allows) and a box for your own answer; **Skip** declines to answer.

- **Enter** sends and **Shift+Enter** starts a new line. Type **/** for a list of commands.
- Type **@** to mention a file or folder of the project: the list narrows as you type, and **Tab** or **Enter** picks.
  Claude gets the file with your message.
- Start a message with **!** to run it as a shell command in the project folder (Git Bash, or PowerShell without it).
  The output shows in the chat, **Esc** stops a command, and Claude sees the command and its output with your next message.
- **Up** and **Down** go back and forth through the messages you've sent (including those of a reopened
  conversation), and **Shift+Tab** cycles the permission mode, as in the terminal.
- Paste an image (**Ctrl+V**, e.g. a screenshot or a copied image file) or drop image files on the message box to
  attach them, up to 10 per message. Large images are scaled down to 2000 px on the longest side.
- While Claude works, the send button turns into a stop button; **Esc** also stops it.
- Below the box are the model and the permission mode (Ask before edits, Edit automatically, Plan mode or Auto mode).
  Click either to change it. A model picked here carries over when the pane switches to the terminal.
- Right-click a message to copy it, or use the **Copy** button on a code block.

The button at the left of each pane's header switches that pane between the chat and the terminal, keeping the
conversation: the terminal resumes the same conversation, and the chat shows it again. Use the terminal for what
the chat doesn't do, such as Claude Code's menus (`/config`, `/resume`).

With **Remote Control** on (the default), every session, chat or terminal, can be reached from the Claude app under
the project's name. In a chat, **● Remote** under the message box shows the connection (green once connected); click
it to open the session in the browser, copy its link, or turn Remote Control off or on for that chat.

The chat runs `claude -p` in streaming JSON mode, which skips Claude Code's "Do you trust this folder?" check.
Only open folders you trust as chats.

### Terminal

Sessions in the terminal use their own console theme: the IDE's terminal colours on the editor background, Cascadia Mono
(or Consolas where Cascadia isn't installed), a bar cursor and a little padding. The scroll bar is hidden;
scroll with the mouse wheel, and use **Ctrl+mouse wheel** to make the text bigger or smaller.

The status bar shows the number of open sessions and which session options are on. Click either one to open the matching view.

Options in the Settings view:

| Option | What it does |
|---|---|
| Chat view | Opens sessions as a chat instead of in the terminal (see [Chat view](#chat-view)) |
| Start with Windows | Opens the launcher when you sign in to Windows (a per-user entry under `HKCU\...\CurrentVersion\Run`). With Reopen tabs and Remote Control also on, your last tabs come back as Remote Control sessions you can reach from the Claude app |
| Reopen tabs | Restores the tabs and split layout you had open when you last closed the launcher, each pane continuing the conversation it had |
| Resume last chat | Starts each new session in the project's most recent conversation (like `claude --continue`) |
| Remote Control | On by default. Starts each session with Remote Control on, named after the project (`claude --remote-control <project>` in the terminal), so you can reach it from the Claude app |
| Run on open | Sends `/run` as each session's first prompt, so Claude starts the project's app when it opens (also applies to tabs reopened at startup) |
| External terminal | Opens projects in Windows Terminal instead of inside the launcher |
| Glass window | Makes the window slightly see-through |

### Open a project from the command line

With the launcher running, this opens a folder in a new tab, using the options that are switched on
(so with Remote Control on, the new session shows up in the Claude app):

```
AgentTabs.exe open <folder>
```

It prints the result and exits with 0 on success or 1 on an error, such as a missing folder or the launcher not running.
A relative folder is resolved against the current directory. Running from source, use
`powershell -File AgentTabs.ps1 open <folder>`.

This lets you start a new project while you're away from the desk: ask a Claude session you're driving with
Remote Control to create the folder and run the command. PowerShell doesn't wait for a windowed program like
`AgentTabs.exe`, so from PowerShell run it as `cmd /c AgentTabs.exe open <folder>`. From bash or cmd it works as is.

Claude Code asks whether you trust a folder the first time it opens there, and nobody is at the desk to answer.
A folder inside one you already trust doesn't ask, so trust your root folder once: run `claude` in it and choose
**Yes, I trust this folder**. New projects created under it then open without the prompt.

### Keyboard shortcuts

These work even while you're typing in a session:

| Keys | Action |
|---|---|
| Ctrl+Tab / Ctrl+Shift+Tab | Next / previous tab |
| Ctrl+PgDn / Ctrl+PgUp | Next / previous tab |
| Ctrl+1 ... Ctrl+8 | Go to that tab (Ctrl+1 is Welcome) |
| Ctrl+9 | Go to the last tab |
| Ctrl+Arrow keys | Move between panes of a split tab |

These work while the launcher itself has focus (not inside a session):

| Keys | Action |
|---|---|
| Ctrl+B | Show or hide the side bar |
| Ctrl+Shift+E | Show the Projects view |
| Ctrl+T | Open a project in a new tab |
| Ctrl+W | Close the active pane |

## Files it creates

| Path | Contents |
|---|---|
| `%APPDATA%\AgentTabs\config.json` | Settings: root folders, pinned and hidden projects, options, window position, side bar, open tabs |
| `HKCU\Console\AgentTabs.Console` | The sessions' console theme, rewritten each time the launcher starts. Only consoles the launcher opens use it |
| `%LOCALAPPDATA%\AgentTabs\error.log` | Details of any error that stopped the launcher from starting |
| `%LOCALAPPDATA%\AgentTabs\types\` | Cached compiled helpers, so the launcher starts faster (safe to delete) |
| `%LOCALAPPDATA%\AgentTabs\AgentTabs.ps1` | The script copied out of the exe |

If `config.json` can't be read, the launcher renames it to `config.json.bad-<date>` and starts with default settings.

## Project files

| File | Purpose |
|---|---|
| `AgentTabs.ps1` | The launcher (Windows PowerShell + WinForms) |
| `build.ps1` | Builds `dist\AgentTabs.exe` |
| `AgentTabs.vbs` / `AgentTabs.bat` | Run the script directly, without building |
