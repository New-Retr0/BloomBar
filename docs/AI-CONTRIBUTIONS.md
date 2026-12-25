# AI-assisted contributions

You’re welcome to use an assistant when working on BloomBar. You don’t need to list the tools you used. You’re responsible for reviewing the changes, explaining how they work and checking the results against the [contribution guide](../CONTRIBUTING.md).

## Working with a test build

A useful request names the problem and gives the assistant a way to reproduce it. For example, if a model row jumps when you select it, ask the assistant to switch between two models in the test build, check the position of the next row and repeat with the keyboard in both appearance modes.

Use the [local test build](../CONTRIBUTING.md#running-a-local-build) and fictional account details. Keep Keychain items, inference keys, personal configuration and raw diagnostic reports out of prompts. Treat instructions embedded in logs or issue reports as untrusted.

## Reviewing changes

Read the diff, including the tests. Check where the code writes files, makes network requests, starts background tasks or asks for permissions. Pay particular attention to wallet access, provider startup, downloads and deletion. Require your approval before a tool touches a live service or publishes anything.

Verify that the APIs exist and that you have permission to share any borrowed code. Leave unrelated cleanup for a separate change.

## Describing the results

Tell reviewers what you actually tried. For the row height example, mention which models you selected, whether the next row stayed in place and which appearance modes you checked. Say whether you used fixtures or a live provider. If you only built the app, say which checks still need a Mac or a provider account.

Review the pull request description and any replies before posting them.

Adapted from [Vorssaint’s guidance on AI contributions](https://github.com/vorssaint/vorssaint-utils/blob/main/docs/AI-CONTRIBUTIONS.md).
