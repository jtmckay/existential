---
sidebar_position: 6
---

# ONLYOFFICE Desktop

- Source: https://github.com/ONLYOFFICE/DesktopEditors
- License: [AGPL-3](https://www.gnu.org/licenses/agpl-3.0.html)
- Alternatives: LibreOffice, Collabora (in-browser), Microsoft Office

**Recommended for documents, spreadsheets, and slides.** A desktop office suite with the
best `.docx` / `.xlsx` / `.pptx` fidelity of the free options — it opens Microsoft formats
without the layout drift you get elsewhere.

:::info[Not a container]
Like [Obsidian](./obsidian.md), this is a desktop app rather than a service the stack runs.
There is no compose file and no `<slug>.EXIST_DOMAIN` hostname. It edits files in place, in
the directory [Nextcloud](../storage/nextcloud.md) syncs.
:::

## Use the desktop app, don't host it

The desktop editors are free and edit everything. ONLYOFFICE's own web version, the document
server, is not worth hosting: editing needs a paid licence. For editing in a browser the stack has
[Collabora](../storage/collabora.md), wired into Nextcloud.

## Setup

1. Download from [onlyoffice.com/desktop.aspx](https://www.onlyoffice.com/desktop.aspx), or
   install the Flatpak: `flatpak install flathub org.onlyoffice.desktopeditors`
2. Point it at your synced Nextcloud directory and open files directly
3. No account and no sign-in required for local editing

Because it edits the files in place, the same automations that touch anything else in the
vault or share can read and write these documents too.
