![SMBServer for macOS](images/SMBServer-Banner.jpg)

# 📂 SMBServer for macOS

**SMBServer** is a native macOS app for sharing folders over SMB on Apple Silicon. Create Samba accounts, decide who can access each folder and see connected clients and transfer speeds in one window.

Current project version **1.0.2** | Build **3** | Developed by **Kevin Tobler** 🌐 [www.kevintobler.ch](https://www.kevintobler.ch)

---

🍎 **Apple Silicon · macOS 14.6 Sonoma or newer**

The app includes Samba 4.25.4 and runs directly on your Mac. You can share folders with Finder and Windows File Explorer without installing Homebrew or running a virtual machine.

[![Download SMBServer](https://img.shields.io/badge/Download-SMBServer-blue)](https://github.com/KeepCoolCH/SMBServer/releases/tag/1.0.2)

---

## What's new in 1.0.2

- **SMB Multichannel on selected interfaces.** When you enable Multichannel and select a network adapter, SMBServer now passes its name, interface index and link speed to Samba when available. This lets clients identify a 10 Gbit/s link that Samba previously reported as 1 Gbit/s.
- **Configuration export.** The exported `smb.conf` includes the same Multichannel settings and adapter details used by the server.

## What's new in 1.0.1

- **Per-account permissions.** Choose `Read & Write` or `Read Only` next to each account.
- **Existing shares keep their access levels.** Accounts on previously read-only shares stay read-only. New assignments default to read and write.
- **Time Machine access.** To enable backups, explicitly grant write access to every assigned account or remove accounts that only need to read. The app never promotes a reader automatically.
- **Stable connection list.** Each IP address appears once, even when a client opens several SMB connections. Transfer rates still include traffic from every connection.

## What's new in 1.0.0

- **Native Samba runtime.** The server reads and writes files directly in the folders you select on your Mac.
- **Independent accounts.** Give someone access to a share without creating a macOS login for them.
- **Bonjour discovery.** Find your Mac by name or copy an IPv4 address from the overview.
- **Time Machine destinations.** Choose a folder for backups and set the capacity shown to the client.
- **Menu bar controls.** Check server status and start or stop sharing without opening the main window.

## 🚀 Main features

### Accounts and shares
- Create Samba accounts independently of macOS user accounts.
- Share multiple folders and choose which accounts can access each one.
- Select `Read & Write` or `Read Only` separately for each account on each share. Newly assigned accounts default to `Read & Write`.
- Configure Time Machine shares with a reported capacity in GB.

### Network and monitoring
- Choose network interfaces or listen on all available IPv4 interfaces.
- Enable or disable SMB Multichannel.
- View connected client addresses and live upload and download rates.
- Copy the Mac’s Bonjour address or an IPv4 address from `Overview`.

### macOS integration
- Switch between English (default) and German.
- Check server status from the menu bar. The folder icon is filled while running and outlined while stopped.
- Close the window with the red button or `Command + W` to keep SMBServer in the menu bar. Choose `Open SMBServer` to return to the main window or `Quit` to exit the app. The server runs independently until you select `Stop Server`.
- Mount a share from the server Mac using `Connect from This Mac`.
- Export an `smb.conf` file from `Overview`.

## 📸 Screenshots

These screenshots show a sample server called `Studio`. The accounts, folder paths, addresses and transfer rates are examples. The displayed speeds are simulated.

| Share | Accounts | Access | Folder |
| --- | --- | --- | --- |
| Projects | Alex, Sam | Alex can edit, Sam can read | `/Volumes/Data/Projects` |
| Archive | Alex, Sam | Alex can read, Sam can edit | `/Volumes/Data/Archive` |
| Mac Backups | Sam | Time Machine, 500 GB reported | `/Volumes/Data/Backups` |

### Overview

The overview shows Projects, Archive and Mac Backups. In this example, the server starts when the app opens. System boot and automatic update checks are disabled. **Received** is traffic arriving at the server. **Sent** is traffic going to clients.

![Studio overview with Mac Backups, startup options, two connected clients and app updates](images/SMBServer-overview-build3.png)

### Accounts

Create Alex and Sam once, then assign them to individual shares.

![Samba accounts for Alex and Sam](images/SMBServer-accounts-build3.png)

### Network

In this example, the server listens on TCP port 445 on `en0`. Interface names vary by Mac.

![Network settings with en0 selected and SMB Multichannel enabled](images/SMBServer-network-build3.png)

### Shared project folder

Alex can edit files in Projects. Sam can open and copy files but cannot create, change or delete them. Use the minus button to revoke one account’s access to this folder.

![Projects with write access for Alex and read-only access for Sam](images/SMBServer-share-build3.png)

### Different permissions on another share

In Archive the roles are reversed. Alex has **Read Only** access and Sam has **Read & Write** access. Changing either setting leaves Projects unchanged.

![Archive with read-only access for Alex and write access for Sam](images/SMBServer-archive-build3.png)

### Time Machine destination

Sam can select Mac Backups as a backup destination. The client sees a reported capacity of 500 GB.

![Mac Backups with Time Machine enabled for Sam](images/SMBServer-backup-build3.png)

## ⚙️ Requirements

- Mac with Apple Silicon
- macOS 14.6 Sonoma or newer
- A free TCP port, normally `445`

The app and bundled binaries target macOS 14.6 or earlier.

## 🔧 Installation

1. Copy `SMBServer.app` to `/Applications` and open it.
2. For port `445`, click `Set Up SMB Helper` in `Overview` if shown.
3. SMBServer refreshes the helper registration when the signing certificate changes, including when switching from a development build to a Developer ID release. If macOS requests approval, open **System Settings → General → Login Items** and allow the SMBServer background item.
4. Follow the steps below to create your first share.

## 🧩 Usage

### Create your first share

1. Open `Accounts`, enter an account name and a password of at least eight characters, then click `Save`.
2. Click `Add Folder` and choose the folder you want to share.
3. Enter a share name, for example `Projects`.
4. Under `Samba Accounts`, click `+` and select the account you created. Each share needs at least one account.
5. Choose `Read & Write` or `Read Only` next to each account. Accounts you leave unassigned cannot open this share.
6. Open `Network` and select the interfaces you want to use. Leaving all interfaces unchecked allows connections on all IPv4 interfaces.
7. Go to `Overview` and click `Start`.

Existing shares keep their previous permissions. When you open a previously read-only share, each existing account starts with `Read Only` access.

Stop the server before editing accounts, shares or network settings. Stopping disconnects clients, so wait for transfers to finish first.

### Connect from another computer

On another Mac, open Finder and press **Command + K**. Enter the address from `Overview`, select the share and sign in with the Samba account assigned to it. On Windows, paste the network path into File Explorer.

| Connection | Example |
| --- | --- |
| Finder via Bonjour | `smb://Studio.local/Projects` |
| Finder via IPv4 | `smb://192.168.1.20/Projects` |
| Finder with a custom port | `smb://192.168.1.20:1445/Projects` |
| Windows File Explorer | `\\192.168.1.20\Projects` |

Replace the example hostname, address and share name with your own. Use `%20` for spaces in an SMB URL. For example, Sam can connect to `smb://Studio.local/Mac%20Backups`.

### Start the server when opening the app

`Start Server on App Launch` is enabled by default. Once you have configured a share, SMBServer starts the server the next time you launch the app. You can disable this option in `Overview` independently of `Start at System Boot`. An already running server keeps its connections. Reopening the main window from the menu bar after a manual stop leaves the server stopped.

### Start at system boot

After configuring your shares, enable `Start at System Boot` in `Overview`. The server runs separately from the app window. To end sharing, choose `Stop Server` from the menu bar.

## 🌐 Networking

### Bonjour and IPv4

SMBServer advertises the Mac’s local hostname through Bonjour. Use the IPv4 address shown in `Overview` when the client cannot discover the Mac by name. A custom port must also appear in the address.

### Network interfaces

Leave the selection empty to listen on all IPv4 interfaces. To limit sharing to your wired network, select only the Ethernet interface. Check the address in `Overview` after changing networks.

### SMB Multichannel

Enable `SMB Multichannel` in `Network` to let compatible clients use multiple connections. Leave the interface selection empty for automatic detection, or select the adapters you want to use. The client decides how many connections to open. The reported link speed is the nominal capacity of the connection. Actual file transfer rates can be lower.

The overview lists each client IP address once and includes traffic from all connections in the transfer rates.

## 💾 Time Machine backups

1. Stop the server and select a dedicated backup share.
2. Assign the backup account. Every assigned account needs `Read & Write` access before you can enable backups. Remove read-only accounts or explicitly change their access.
3. Enable `Allow Backups` and adjust `Reported Capacity`.
4. Start the server. On the client Mac, open **System Settings → General → Time Machine** and add the network destination.

> [!NOTE]
> Time Machine shares allow writing. The reported capacity tells the client how much space to plan for. It does not reserve disk space or enforce a filesystem quota.

## 🔄 Updates

Open **Overview → App Updates** and enable **Automatically Check for Updates** to check once a day while the app is open. This is off by default. Choose **Check for Updates…** in the app menu, menu bar or overview to check at any time.

SMBServer compares the version and build number with the installed copy. A higher version or a higher build of the same version triggers an update notice. Choose **Open Download** to open the DMG in your browser or **Later** to keep working. Checking and downloading leave the server running.

Wait for file transfers and backups to finish. Choose `Stop Server`, quit SMBServer and replace the app in `/Applications`. Open the new version, check your shares and start the server again. The app stores settings separately from the application bundle.

## 📁 App data

SMBServer keeps its local state in `~/Library/Application Support/SMBServer/`.

| File | Contents |
| --- | --- |
| `server` | Share paths, account assignments and network settings |
| `users` | Samba account names and password hashes |
| `private/passdb` | Samba password database generated at startup |
| `smb.conf` | Active configuration generated at startup |
| `status` | Server state, client addresses and transfer rates |

Shared files stay in their original folders. Removing a share removes its configuration and leaves the files in place.

> [!WARNING]
> Keep `users` and `private/passdb` private. Exclude them from public bug reports and repositories. Review exported configurations for local paths and account names before sharing them.

## 🌍 Language

English is the default. Open `Overview` and choose German under `Language` to switch the interface. The app remembers your choice.

## 🛠️ Troubleshooting

| Problem | What to check |
| --- | --- |
| SMB helper timeout | The app stops waiting after 10 seconds. Choose `Set Up SMB Helper` and approve the background item if prompted. Then select `Start` again. You can also choose `Stop` during startup. |
| SMB helper unavailable | Open the installed copy in `/Applications`, run `Set Up SMB Helper` and check background item approval. |
| Port 445 already in use | Check whether macOS File Sharing or another SMB server is running. Alternatively, choose a port from `1024` to `65535` under `Network` and include it in the client URL. |
| Server missing in Finder | Try the IPv4 address from `Overview`. Check that the selected interface is online and reachable from the client. |
| Access denied | Check the account assigned to the share, its access level and the Mac user’s folder permissions. |
| Connecting from the server Mac fails | In `Overview`, use `Connect` beside the share under `Connect from This Mac`. |

## 🧑‍💻 Build from source

Open [SMBServer.xcodeproj](SMBServer.xcodeproj) in Xcode, select the **SMBServer** scheme and choose **My Mac**. Build the app and copy the product to `/Applications` before registering the helper.

The project includes the native runtime in [Runtime/Samba](Runtime/Samba). If you use your own signing team, update the team in Xcode and the matching code-signing requirement in [Listener.swift](SMBServer/Listener.swift). Keep the app identifier and helper requirements consistent.

The optional [runtime build script](Runtime/build.py) downloads and verifies Samba and the macOS patch, applies the [project adaptations](Runtime/prepare.py) and [packages the signed binaries](Runtime/package.py). It expects build tools and libraries under `/opt/local`, including Python 3.13 and pkg-config.

To rebuild the bundled runtime with your own signing identity, run the following command from the project directory.

```sh
python3 Runtime/build.py "Apple Development: Your Name (TEAMID)"
```

The build uses the [Sonoma package checksums](Runtime/sonoma.sha256) to verify the external libraries. The packaging step checks the minimum macOS version of every binary before signing it.

## 📦 Third-party software

SMBServer bundles [Samba](https://www.samba.org/). See the included [Samba license](SMBServer/Samba-LICENSE.txt) and [runtime build script](Runtime/build.py) for the license text and source references.

---

## 🧑‍💻 Developer

**Kevin Tobler**  
🌐 [www.kevintobler.ch](https://www.kevintobler.ch)
