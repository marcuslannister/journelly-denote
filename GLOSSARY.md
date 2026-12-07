# journelly-denote

Incrementally imports journal entries from a read-only `Journelly.org` source file into daily `denote-journal` Org files.

## Language

**Journelly Entry**:
A single timestamped entry parsed from `Journelly.org`, including its date, time, optional location, tags, properties, and body.
_Avoid_: Note, item, record

**Denote Journal File**:
A daily Org file managed by `denote-journal` that holds chronologically merged entries for one calendar date.
_Avoid_: Daily file, target file, org journal

**Asset Link**:
An Org link in a **Journelly Entry** that points to a local file inside `Journelly.org.assets/`, copied into `attachments/` on import.
_Avoid_: Attachment URL, local link, media link

**Web Link**:
A bare `http://` or `https://` URL in a **Journelly Entry** (standalone or inline in prose) outside existing Org links, code/example blocks, and verbatim markup, converted into an Org `[[url][title]]` link on import.
_Avoid_: Link, bare link, external asset

**Synced Entry**:
An Org entry inside a **Denote Journal File** that was imported from a **Journelly Entry** and linked to it by identity.
_Avoid_: Imported block, journal block, synced note

**Sync Conflict**:
A state where both a **Journelly Entry** and its **Synced Entry** have changed since the last sync, causing sync to skip the update and report a warning.
_Avoid_: Merge conflict, edit clash, dirty entry
