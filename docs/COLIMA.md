# Colima

Colima runs a Docker engine inside a small Linux VM. Container Deck manages it next to Apple's container platform. The two do not share containers: Apple's screens show Apple's containers, and the Colima screen shows what runs in Colima. Docker commands in your terminal keep working against Colima as before.

## What you can do

| Where | What |
|---|---|
| Sidebar, Colima, Overview | VM status, CPUs, memory, disk, Docker socket and context, counts, Resize, Clean Up Everything, Update and Uninstall |
| Containers | Start, stop, restart, pause, logs, remove. Compose projects show as a tag |
| Images | Pull, remove, remove unused |
| Volumes | Create, remove, remove unused. Shows size and how many containers use each |
| Networks | Create, remove, remove unused. The built in networks cannot be removed |
| Toolbar, Clean Up | Remove stopped containers, unused images, unused volumes, unused networks or the build cache, or everything at once |
| Dashboard | A runtime filter: All, Apple or Colima |
| Settings, Components | Colima version, update and install method |

Every removal asks first. Clean Up says how much space it freed.

## Install and remove

Container Deck installs Colima together with the commands that go with it: `docker`, `docker compose` (and the older `docker-compose`) and `docker buildx`. That is `brew install colima docker docker-compose docker-buildx`, and Lima, which Colima runs on, comes as a dependency. If `docker compose` is not found afterwards, the Homebrew plugin folder is added to `~/.docker/config.json`, and every other setting in that file is kept. Update runs `brew upgrade colima`.

Uninstall removes Colima alone and asks whether to keep or delete the VMs. Deleting them removes the images and volumes inside. The docker commands stay installed because other tools use them.

Only real Colima installs are used (`/opt/homebrew/bin/colima` or `/usr/local/bin/colima`). A wrapper script in `~/.local/bin` is ignored on purpose.

## VM size

A new VM starts with the CPUs, memory and disk you pick. Resize stops the VM, starts it again with new sizes and keeps your data. The disk can only grow. The runtime and architecture are fixed when the VM is created.

The same from Terminal:

```bash
colima stop
colima start --cpus 4 --memory 8 --disk 100
```

## How it works

Container Deck runs the `colima` command for the VM (`start`, `stop`, `restart`, `delete`, `list --json`) and talks to the Docker Engine API on `~/.colima/<profile>/docker.sock` for everything inside it. Logs and image pulls use the `docker` command so they behave like a terminal. The code is in `Sources/DeckCore/Colima/` and `Sources/ContainerDeck/Features/Colima/`.

Only Colima VMs that use the Docker runtime have a socket to read. A VM with the containerd runtime shows its status but not its containers.

## Tests

Parsers and requests run against recorded output. Live checks against a real VM run with `DECK_REAL_COLIMA=1 swift test --filter Colima`. They create and remove only `deck-test-*` names, and the volume cleanup check skips itself when the VM has volumes of its own.
