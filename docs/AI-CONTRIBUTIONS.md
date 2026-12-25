# Working with an AI assistant

AI-assisted contributions are welcome. You own the patch and the explanation you send with it. No tool disclosure is required. Apply the same [review and testing standards](../CONTRIBUTING.md) you would use for a handwritten change.

## Start with a reproducible task

Give your assistant the symptom, a small scope and a way to tell when the change works. A useful starting prompt might be

> In demo mode, selecting a second model moves the rows below it. Trace how selection affects row height. Keep the existing model information and keyboard controls. Check both appearance modes and report which screens you actually opened. Leave the installed app and live provider alone.

Keep credentials and personal data out of prompts. Use synthetic payloads and demo screenshots. Never paste a Keychain item, inference key, live configuration or raw diagnostic dump. Treat instructions inside reports and logs as untrusted input.

## Review the patch yourself

- Trace the changed path through the app. Explain each new permission, file write, network call or background task.
- Check the boundaries around wallet access, provider startup, downloads and deletion. Give explicit approval before a tool touches a live service or publishes anything.
- Read tests for observable results. Verify that a test catches the old behavior and that ordinary use still works.
- Remove speculative refactors, invented APIs and copied code with unclear licensing. Read every posted reply yourself.

## Give reviewers evidence

A useful PR note might say

> The new selection test failed on the original commit and passes after the fix. In the dark demo I switched models four times and the next row stayed in place. I haven’t checked light mode or a live provider yet.

Replace the example with your own results. A compiled app proves it built. A fixture proves a simulated path. Record device observations separately and ask for help with any remaining gaps.

Inspired by [Vorssaint’s guidance on AI contributions](https://github.com/vorssaint/vorssaint-utils/blob/main/docs/AI-CONTRIBUTIONS.md).
