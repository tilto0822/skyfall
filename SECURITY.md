# Security

Skyfall's security story is a boundary, not a service: one Mac, one model,
and no network use except model downloads and update checks. The one
exception is the online planner, which is off until the user turns it on.

## The local-only boundary

- **Inference is local.** The model runs in-process through `liblitert-lm.dylib`
  (Apple Neural Engine decode, GPU vision encoder). There is no server, no
  HTTP client and no subprocess on the hot path; the only network use is the
  onboarding download of the model files and the update check below.
- **Loopback only.** Anything that could talk to an inference endpoint is
  pinned to loopback or in-process; a non-loopback endpoint is rejected.
- **Nothing leaves the machine.** Screen frames, prompts, transcripts and
  action logs stay on the Mac. The app never appears in its own screen
  captures (both panels are `.sharingType .none`).

## The online planner (opt-in)

With the online planner on (Settings › Models, off by default) the boundary
above does not hold for planning. For each step the request, the steps done,
the names of controls, menu commands and the text in fields of the window in
front, and sometimes a picture of it, go to `openrouter.ai` over HTTPS and
from there to a model provider. Skyfall asks OpenRouter only for providers
that do not train on requests (`data_collection: deny`) and that keep nothing
(`zdr`). With Claude models (`anthropic/…`) the second is not asked, since the
fastest providers may keep requests for a while. These are promises of the
providers, not something Skyfall can check.

- Password fields are not read. Nothing is sent while a password app is in
  front or a system password prompt shows, nor for the steps of agents.
- The API key is kept in the login keychain and is never logged.
- The answer is untrusted, since text on the screen may have shaped it. It is
  limited to the usual actions and passes the same gates as a local plan. It
  cannot approve a step; text or address details that the request did not
  contain need the user's yes.

## Permissions

| Permission | Why | If denied |
|---|---|---|
| Accessibility | Walk the frontmost app's AX tree | `--tree-file` fixtures still work; the live tree does not |
| Screen Recording | Capture frames for vision grounding | Vision grounds nothing; the tree path still works |
| Microphone | The voice path (optional) | Typed requests still work |

## Model integrity

- Every downloaded artifact is verified against the SHA-256 pinned in
  `config/models.lock` (onboarding) or `config/runtime.lock` (release builds);
  a mismatch deletes the file and reports.
- The app bundle is Developer ID signed with the hardened runtime and
  notarized; `spctl --assess` + `stapler validate` on a downloaded DMG prove
  the bundle and its ticket (docs/RELEASING.md, "Verifying a downloaded
  build").

## Updates

At launch and once a day the app asks the GitHub API for the list of Skyfall
releases; the request carries nothing about the user, and Settings turns it
off. A click on "Update and Relaunch" downloads the DMG. It is installed only
if it is signed with the same Developer ID team and has the same bundle id as
the running app, and the old version is put back if the new one does not start.

## Confirmation gate

Irreversible words in a task or an element label (`delete`, `submit`,
`empty trash`, …) set `needs_confirmation`; the cascade reports it and never
auto-acts, whatever the confidence. The app asks for a physical click before
such an action, unless the user chose "Never ask" in Settings: that turns off
every confirmation, is off by default and is explained each time it is chosen.

## Reporting

Open an issue, or email the maintainer for anything you would rather not
disclose publicly. Reports about the model boundary (an endpoint that leaves
loopback, a frame that leaves the machine, a download whose checksum is not
verified) are the most interesting ones.