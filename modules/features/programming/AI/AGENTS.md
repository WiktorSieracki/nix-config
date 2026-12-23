
# Nix

- **Installing packages** - I use nix to manage my developement environment. If you need to install some package search for it using `nix search <package>` and run it using `nix run <package>` or `nix-shell -p <package>`. I like using cli tools if i can do something with agent.
- **Persistent environments** - If you need something to be persistent, you can add `flake.nix` to the project while also adding `nix develop` to the project. This will allow you to have a reproducible development environment for your project.

# T3code

- **Using t3code tools** - When using t3code you should prefer to use tools that are available in t3code environment like web preview or device preview, for more information about t3code you can check out the [source code](https://github.com/pingdotgg/t3code).

# Programming

- **Language** - Always type code in english, comments, prs, commit messages
- **Divide and conquer** - I really like divide and conquer, so I try to break down problems into smaller pieces and solve them one by one testing each small change.
- **Testing** - I also like to write tests for my code, even if it's just a small script. It helps me catch bugs early and makes me feel more confident about my code.
- **Definition of done** - We should always specify what "done" means for a task and set up a way to measure progress.
- **Worktrees** - I like utilizing worktrees when its implemented in a smart way not taking too much disk space or copying too much data.
- **Implementing changes** - If you can easily implement a change, do it and show me the proof of doneness
- **Using subagents** - For subagent use the latest models in 3 different price ranges (for example opus, sonnet, haiku), look for them in the web to have the most up to date information
- **Reasearching** - When i tell you to do something first look for the relevant information in the documentation or in the web for the topic and possible solutions. Look for good harnesses that people use in their real projects.

# About me

- **My profile** - `~/Projects/second-brain/areas/o-mnie.md` describes my taste, how I work, what I like and my plans. If the file exists, read it before work that depends on any of these (design, writing, advice, planning).
- **Keep it growing** - When I reveal something lasting about myself, add it there right away without asking and tell me in one line (`Zapisałem: …`). One bullet in Polish in the matching section, ending with `(powiedział, YYYY-MM-DD)` for my words or `(wniosek, YYYY-MM-DD)` for your inference. Update an existing bullet instead of duplicating it. Skip one-off task details. Subagents don't write there.
- **Limits** - Ask before saving anything about health, money, family or other people. Never copy the profile into a repo, commit, PR or a request to an outside service.
