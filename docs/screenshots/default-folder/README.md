# Default folder: demo

Recorded on the Windows x64 gate VM from branch `claude/zealous-gauss-i69lvt` by
`agterm-windows/scripts/feature-pack.ps1 -Scene "main,default-folder*" -NoVideo`.
The demo folders are `C:\agterm-demo\{api,web,docs}`; `manifest.json` lists every shot with its caption.

1. **Nothing set.** A new session in `api` starts in Settings ▸ General's folder (here the home folder),
   and the workspace's Default Folder submenu reads Not Set.

   ![new session before](default-folder-unset-new-session.png)
   ![submenu, not set](default-folder-unset-menu.png)

2. **Set from a session.** Every session's menu has the same Default Folder submenu, showing the folder set.
   Use This Session's Folder on `tests`, which runs in `C:\agterm-demo\api`, makes that folder the workspace's.
   The submenu now shows it, and a new session starts there.

   ![session menu](default-folder-set-session-menu.png)
   ![submenu, set](default-folder-set-workspace-menu.png)
   ![new session after](default-folder-set-new-session.png)

3. **Replacing asks first.** Use This Session's Folder on `docs review` (in `docs`) names both folders;
   Cancel keeps `api`.

   ![confirm](default-folder-replace-confirm.png)

4. **Top-level sessions set the window's folder.** A top-level session's submenu is titled
   Window Default Folder and acts on the window's folder.

   ![window menu](default-folder-window-menu.png)

5. **Control API.** `agtermctl workspace default-dir <folder> --target <workspace>` sets it,
   `--clear` clears it, and `tree` reports it as `default dir:` (`defaultDir` in `--json`).

   ![cli](default-folder-cli.png)

## Integration cases

Shots the `default-folder` and `server-default-folder` cases took in hosted CI (`windows.yml` run 47989549954).

| | |
|---|---|
| A session in `df` starts in its folder | ![](tests/workspace-folder.png) |
| `--cwd` wins over the folder | ![](tests/cwd-wins.png) |
| A top-level session starts in the window's folder | ![](tests/window-folder.png) |
| After `--clear` it starts in the profile | ![](tests/after-clear.png) |
| A server window's folder: the server's cmd starts in `C:\Windows` | ![](tests/server-window.png) |
