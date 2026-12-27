# Siri and Apple Intelligence: research and a first set of intents

Status: approved by the user with the defaults below (arch → isos 20261115044457, backlog `20261107023246`); intents 1 and 4 are built (see "Decisions made"), 2 and 3 come later. Researched on 2026-11-15; this moves with each iOS release, so re-check before building.


## What the current iOS lets Siri do with a third-party app

- **Three layers, in order of age:**
  - **App Intents and App Shortcuts** (iOS 16 onward): an `AppIntent` with parameters, run by Siri, Shortcuts, Spotlight, the Action button and Control Center. An `AppShortcutsProvider` gives phrases that work with no setup ("Hey Siri, <phrase> in FXIsoscope"). The phrase must name the app.
  - **App Entities and schemas** (iOS 18 onward): `AppEntity` values (a session, a window) with a `DisplayRepresentation`, found by an `EntityQuery`, optionally indexed in Spotlight (`IndexedEntity`). Schema domains (messages, etc.) are for first-party-shaped actions; FXIsoscope fits none of them, so its intents would be custom.
  - **Siri AI** (iOS 27.3 beta, Developer Preview opened 2026-11-03): the new conversational Siri. It calls an app's intents as tools (`@AppIntent(.tool)` on an existing intent), understands natural phrasing and personal context, uses onscreen awareness (`NSUserActivity`, `.appEntityIdentifier`), shows results as `CardSnippet` views, can chain actions across apps, and takes "skills" that teach it a multi-step flow. It can reach any entity in the Spotlight semantic index, not only schema ones.
- **Siri AI's limits today** (Apple's Developer Preview page and news post):
  - Developer-signed builds on a device with Apple Intelligence only. It is not available to external TestFlight testers or the App Store build until it ships to customers "in a few months", with App Store submission opening in the spring. FXIsoscope is development-signed and installed to the user's own phone, so it is in the supported group.
  - While the app is in the background, a request has to name the app. In the foreground, with a Live Activity, or in a continued Siri conversation, it doesn't.
  - Not in the EU, not under 13, six languages (English among them). Server-side Siri AI has daily usage limits. The API "may change" during the preview.
  - Apple says a first-party-wide rollout of more app control is expected in spring 2027; third-party behaviour on release may differ from the beta.
- **Locked phone:**
  - Each intent and entity has an `IntentAuthenticationPolicy`: `alwaysAllowed` (runs on a locked device), `requiresAuthentication` (the system asks for Face ID or passcode first, and Siri can then continue), or `requiresLocalDeviceAuthentication` (the person must unlock the device).
  - Entity information is shown with no authentication by default, so anything private must say so. A per-property policy only covers what Siri says; an intent that returns sensitive data in its result needs the policy on the intent.
  - An intent runs in the app's process in the background, so what it needs (the pairing token) must be readable while locked. FXIsoscope's token is stored `AfterFirstUnlockThisDeviceOnly`, so it is readable on a locked phone after the first unlock since boot.
- **Reading a reply back:** an intent returns `.result(dialog:)`, which Siri speaks (and shows, with an optional snippet view). That works on AirPods and a locked screen when the policy allows. Long text is better as a short dialog, with the full text left to the app. Siri AI can also answer a follow-up about a returned entity.
- **Confirmation:** Siri may ask the person to confirm an action with side effects, and the new `OwnershipProvidingEntity` protocol marks content others see. Apple's security session (WWDC26 347) warns that a model can be misled by untrusted text it reads (indirect prompt injection), and advises deterministic confirmations and authentication for side-effecting tools. A transcript is exactly such text, so this matters here.
- **What the newer Siri adds** over plain App Intents: natural phrasing without a fixed phrase, no app name needed in the foreground, entity lookup by meaning, cross-app chains ("send the latest reply to <person> in Messages"), and onscreen references ("answer that one").


## What the harness wire already has

- **Reading:** the window list and each session's status and summary; an agent session's transcript, live, with a catch-up on attach (`HarnessAgentWatch`); the usage limits gauge.
- **Writing:** sending a message to a session (the composer's Send, and Queue while MICA works), and Stop.
- **Deciding:** approvals (Approve, Deny) and questions (answers), already usable from a notification (`NotificationAnswer`, `PushCenter`) without opening the app, over the same connection code.
- **Gap, one:** the phone holds a live stream only while the app runs. A background intent needs a one-shot path: connect, ask, answer, drop. `HarnessConnection` can do this (the notification actions already do), but "latest reply of session X" would have to be read from the catch-up, which replays a whole transcript, so a cheap "last assistant text" is worth asking for. That is a contract addition for fx-macroscope's side, additive only.
- **Gap, two:** the phone's list of windows and sessions lives in `AppState`; an intent has to rebuild enough of it, headless, from the stored pairings.
- **Gap, three:** nothing identifies a session across launches except its harness ref, so a `SessionEntity` would use that, plus the microspace name as its spoken title.


## Proposed first set

Order is by value over risk; each is its own `AppIntent` in a shared Intents file, with an `AppShortcutsProvider` phrase and, once Siri AI ships, `@AppIntent(.tool)`.

- **1. What's the suite doing?** (`SuiteStatusIntent`)
  - **Does:** speaks a one-line summary: how many sessions are working, waiting on the user (an approval or a question), or idle, and the usage level ("two working, one needs you, usage at 40%"). Result card: the list.
  - **Needs from the wire:** the windows' summaries only, which exist. A headless "connect to each window, read the list, drop" path.
  - **Security:** reveals session counts and states, not content. Policy: `alwaysAllowed`, so it works on the lock screen and on AirPods. The user to confirm he is happy for that.
- **2. What did <session> last say?** (`LatestReplyIntent`, parameter `SessionEntity`)
  - **Does:** speaks the latest assistant reply, shortened, and returns the full text in the card.
  - **Needs from the wire:** the session's last assistant text. Exists only through a full catch-up today; ask for a cheap last-reply field or request (contract addition, additive).
  - **Security:** transcripts can hold code, secrets, mail text. Policy: `requiresAuthentication` at least; I'd choose `requiresLocalDeviceAuthentication` so it never speaks on a locked phone. Also spoken aloud, so the user should decide on AirPods versus a speaker.
- **3. Tell <session> …** (`SendMessageIntent`, parameters `SessionEntity` and text)
  - **Does:** sends a message to a session (Queue if it is working), and says so.
  - **Needs from the wire:** the composer's send path, which exists.
  - **Security:** this starts work on the user's Mac, so it has side effects and, under Siri AI, is a prompt-injection target (text Siri read from elsewhere could end up as the message). Policy: `requiresLocalDeviceAuthentication`, plus a confirmation that reads the text back ("Send this to fx-isoscope?"), always, with no "skip confirmation".
- **4. Open <session>** (`OpenSessionIntent`, `openAppWhenRun`)
  - **Does:** opens the app on a session. No data leaves the phone.
  - **Needs from the wire:** nothing new; the app's `tapRoute` already opens a session from a notification.
  - **Security:** requires unlock anyway, because the app opens.
- **Later, not first:**
  - **Approve or deny** from Siri. It is the riskiest action (it runs a command on the Mac). If it comes, `requiresLocalDeviceAuthentication`, confirmation that reads the command out, and no chain from another app's text. The notification path (Face ID prompt aside) already covers the need, so I'd wait.
  - **Answer a question** from Siri: same care as send.
  - **Stop a session**: low risk, but a mis-hear costs work; confirm.
  - **Onscreen awareness** (`.appEntityIdentifier` on the transcript and session rows) so "answer that" and "what did it just say" work from inside the app.
  - **Skills** (Siri AI): a "status then catch me up" flow, once the individual tools behave.


## Care and decisions for the user

- **Lock-screen policy per intent:** the list above is my default (status open, everything else needs unlock). The choice is the user's.
- **Spoken content:** a reply read aloud can be overheard; consider a short summary first.
- **Siri AI is a preview:** nothing in 1 to 4 needs it. App Shortcuts work on today's iOS with named-app phrases, and `@AppIntent(.tool)` can be added later without changing the intents. Building against 27.3 beta APIs now means rework when they change.
- **Test limits:** Siri AI needs a device with Apple Intelligence on the 27.3 beta, so the user's phone must be on that beta; the simulator can't check speech.
- **Where the code lives:** a new `Intents/` group in this app, sharing the pairing and `HarnessConnection` code; no change to macs's `Packages/`, other than one additive "last reply" request if the user wants intent 2.
- **Order of work, if approved:** the headless one-shot connection and the entities, then intent 1, then 4, then 2 (with the wire addition), then 3.


## Decisions made (15 Nov)

- **App Shortcuts first**, on today's iOS, with named-app phrases; not the Siri AI beta APIs (`@AppIntent(.tool)` can be added later).
- **Lock policy:** intent 1 (suite status) is `alwaysAllowed`, so it works on a locked phone and over AirPods. Intents 2 and 3 will need local device authentication; intent 4 opens the app, so the phone is unlocked anyway.
- **Order:** the headless one-shot connection and the entities, then 1, then 4: built. Later: 2 (a short summary first, plus a wire addition for the last reply, which arch plans) and 3 (a read-back confirmation, always).
- **Built as:** `FXIsoscope/Intents/`: `SuiteReader` (headless `list` of each paired window), `SuiteSnapshot` (the states and the spoken sentence), `SessionEntity` and `SessionQuery`, `SuiteStatusIntent`, `OpenSessionIntent`, `FXIsoscopeShortcuts`, and `UsageMemory` (the usage level, which `list` doesn't carry: the app writes the last it saw as the limits arrive on a live session, and the intent says it for a day).
- **Intents 2 and 3 built (1.104.0):** no wire addition was needed.
  - **Latest reply** (`LatestReplyIntent`, needs the phone unlocked): `conversation-history` for the newest page (20 entries), the newest assistant text in it, paging back with `before` up to 3 pages (`LatestReply`). Siri says the first sentence or two, at most 300 characters, markdown and code stripped (a heading counts as a sentence); the card shows the whole reply as plain text, with an Open session button. A working session is said to be working first, then its last finished reply. No reply, a missing session or a failed request is said plainly.
  - **Tell a session** (`TellSessionIntent`, needs the phone unlocked): always reads the message back ("Send '…' to …?") and waits for a yes. Then `SessionMessage` sends it as the composer does: input at a `prompt` gate, queued with no gate (MICA working); an open approval, question or shell gate, a `$` line or an ended session is refused with the reason. It says "Sent", "Sent: queued for when it's ready" or "Not sent: …".
  - **Phrases:** "What did my agent say in FXIsoscope", "Read the last reply in FXIsoscope", "What did (session) say in FXIsoscope"; "Tell an agent in FXIsoscope", "Send a message in FXIsoscope", "Tell (session) in FXIsoscope".
  - **A 204 from the harness** (an input that went through) is now a success for the one-shot `exchange`.
- **Not yet tried by ear:** the simulator can't check speech. Phrases to try: "What's the status in FXIsoscope", "How are my agents in FXIsoscope", "Open (a session) in FXIsoscope". If Siri mishears the app's name, add alternative names (`INAlternativeAppNames`).


## Sources

- Apple, "Siri AI is now open to all developers" (3 November 2026), and the Siri AI Developer Preview, "Bringing custom actions and content to Siri" documentation pages.
- WWDC26 session 347 (securing agentic features), known from its search summary only; I could not fetch its transcript.
- `IntentAuthenticationPolicy` documentation.
- Press coverage of the preview: The Verge (3 November 2026), AppleInsider (8 November 2026); I couldn't fetch these two here, so their claims (third-party support waiting until spring) are from the search snippets only.
