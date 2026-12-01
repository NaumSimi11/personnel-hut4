# Coding standards

> Owner: Nikola M. The **reviewer** enforces these (`team-workflow:review`). The implementer doesn't preload them.
> Only judgement calls belong here. If a tool could detect a rule, make it a lint rule or a gate in `.claude/gates.json`, and delete it from this file.

## Design
- Deep modules: a lot of behaviour behind a small interface. Avoid shallow pass-through layers.
- Name things with `GLOSSARY.md` terms. A new concept gets a glossary entry first.
- Keep side effects at the edges. Keep logic pure and testable through the module's interface.

## Data
- Create new objects instead of mutating inputs and shared state.
- Validate all external input at the system boundary, against a schema, and fail fast with a clear message.

## Errors
- Handle errors where you can act on them. Never swallow them silently.
- Messages users see are friendly. Logs carry the detail.

## Size (guidance; the reviewer flags these, it doesn't block on them)
- Functions under 50 lines, files under 800, nesting under 4 levels.

## Tests
- Test behaviour through public interfaces, not implementation details.
- Each acceptance criterion has a test that fails without the change.
