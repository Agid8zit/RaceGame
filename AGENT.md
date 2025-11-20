# AGENT.md – Roblox Car Game (Creation + Racing)

## 0. Purpose of this document
This file tells the AI agent how this project works and how to modify it safely.

**Core goals:**
- Two main experiences:
  - **Creation Place** – players build and save custom cars.
  - **Racing Place** – players race those cars.
- **Authoritative server logic:** anti-cheat friendly.
- **Stable APIs & surgical edits:** do not randomly rename or restructure.
- **Minimize `Instance.new`** where we can use pre-built templates.

If anything in this file conflicts with inline comments in the code, **treat this file as the higher-level “design intent”** and try to reconcile rather than overwrite behavior.

## 1. High-level game overview
### 1.1. Game structure
- **Universe:** 1 Roblox experience with **at least two Places**:
  - **Creation Place (“Car Creator Hub”)**
  - **Racing Place (“Racing Arena”)**

**Both Places share:**
- Common data model and conventions.

### 1.2. Core systems
- Car Creator System
- Inventory System
- Currency System
- DrivePass System
- Data & Save System

## 2. Coding rules & style
### 2.1. Surgical mode edits
- Edit functions in place.
- Keep APIs stable.
- Delete obsolete code with a one-line comment.

### 2.2. Ask for missing context
- Never assume missing modules; request them.

### 2.3. Instance.new usage
- Prefer cloning templates.
- Allow Instance.new only when unavoidable.

## 3. Folder and module structure
(Condensed here due to length; full text available in chat.)

## 4. Events & networking contract
- Full recommended RemoteEvents, RemoteFunctions, and BindableEvents.
- Includes all creation, inventory, racing, and teleportation events.

## 5. Car Creator specifics
- Grid snapping
- Unique ID encoding
- Server validation
- Template‑based part placement

## 6. Racing Place specifics
- Car loading
- Race flow
- Anti‑cheat principles

## 7. Data & persistence
- Single key per player
- JSON structure for saves
- Robust save pipeline

## 8. Safety and anti-cheat
- All client input untrusted
- Server authority for everything

## 9. AI reminders
- Two Places
- Minimal Instance.new
- Always surgical
- Server authority
- Backwards‑compatible data model
