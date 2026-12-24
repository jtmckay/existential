---
sidebar_position: 3
---

# On your phone

These services have Android apps, so the parts of the stack you reach for most come with you. None of this is deployed by Existential — they're clients you install.

| App | What it gives you |
|---|---|
| [ntfy](./ntfy.md) | The stack's notifications: the digest, a run that needs you, something broken |
| [Immich](./immich.md) | Your photos, and camera-roll backup |
| [Navidrome](./navidrome.md) | Your music, through [Tempus](https://github.com/eddyizm/tempus) (free) or Symfonium (paid) |
| [Audiobookshelf](./audiobookshelf.md) | Podcasts and audiobooks, picking up where you stopped, through its own app or Symfonium |
| [Home Assistant](./homeassistant.md) | House controls and automations, plus presence detection from the phone itself |
| [Obsidian](./obsidian.md) | The vault, editable offline; changes reconcile when the folder next syncs |
| [Nextcloud](../storage/nextcloud.md) | Files on demand, and automatic camera-roll upload |

## Camera roll

[Immich](./immich.md)'s own app backs up your camera roll. Nextcloud's auto-upload, pointed at a
folder in `workspace`, is for what a routine should read: a photo of a receipt or a whiteboard
becomes text ([Voice and Photos](../flows/voice-and-photos.md)).

## Keeping the vault in step

Nextcloud syncs the vault directory, and Obsidian opens it in place — on most devices that is
all you need.

Android's scoped storage can get in the way: depending on the version and where the Nextcloud
app keeps its local copy, Obsidian may not be able to open that directory directly. Where that
happens, [FolderSync](https://foldersync.io/) mirrors the two folders on a schedule and
Obsidian points at the local copy instead.

Obsidian also offers its own first-party sync service, which handles this case (and end-to-end
encryption) without the extra moving part. Either approach works; see
[Obsidian](./obsidian.md#sync-to-your-phone) for the setup steps.
