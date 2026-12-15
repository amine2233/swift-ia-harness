# ``AIHarnessSkills``

Reusable instructions (`SKILL.md`) for any task and any provider, with a parametrable policy.

## Overview

A ``Skill`` is a folder with a `SKILL.md`: YAML front matter (`name`, `description`, other keys kept as
``Skill/metadata``) and markdown instructions — the convention used by Claude Code, Codex and other agents.

Skills come from ``SkillSource``s, merged by a ``SkillCatalog`` (the closest origin wins on a name clash:
bundled < home < ancestor < project < user):

| Source | Use |
| --- | --- |
| ``AgentsDirectorySkillSource`` | `.agents/skills` in every folder from `$HOME` down to the working directory (servers, macOS apps, CLIs) |
| ``DirectorySkillSource`` | any folder of `<skill>/SKILL.md` (explicit server paths, an app's user skills) |
| ``BundleSkillSource`` | skills shipped in an app or package bundle (iOS) |
| ``StaticSkillSource`` | skills built in code |

A ``SkillPolicy`` decides what applies — every field is a parameter:

- `defaults`: always applied (e.g. a house style);
- `requestable`: what callers may add **by name** (nil = any, empty = none) — a client never sends skill content;
- `allowUserSkills`: whether end-user skills are offered;
- `maxSkills`, `maxCharacters`: bounds on one selection.

```swift
let catalog = SkillCatalog(
    sources: [AgentsDirectorySkillSource()],
    policy: SkillPolicy(defaults: ["ticket-writing"], requestable: ["given-when-then"]),
    logger: logger
)
let skills = try catalog.select(request.skills)           // defaults + requested, validated
let task = DraftTicketTask(request).with(skills: skills)  // works with every provider
```

``SkilledTask`` appends the skills to the task's instructions, after its own rules (which keep precedence on
the answer format). Unknown, forbidden or oversized selections throw ``SkillError``; its
``SkillError/generationError`` maps them to `AI_INVALID_INPUT` (HTTP 422 in the Vapor example). A broken
`SKILL.md` is logged and skipped, never hiding the other skills.

Server and app examples: the Vapor backend reads `.agents/skills` + `SKILLS_*` environment variables and serves
`GET /api/ai/skills`; the iOS app ships skills in its resources, lets the user write or import their own
(Settings › Skills) and sends only names to a server.

## Topics

- ``Skill``
- ``SkillFile``
- ``SkillSource``
- ``AgentsDirectorySkillSource``
- ``DirectorySkillSource``
- ``BundleSkillSource``
- ``StaticSkillSource``
- ``SkillCatalog``
- ``SkillPolicy``
- ``SkilledTask``
- ``SkillError``
