# memory

Work memory for pi. Each task is a numbered file in the Obsidian vault, and it is linked to every pi session that worked on it. Use it to search past work and to write week, month, or year reviews.

## Who does what

```mermaid
flowchart TD
    classDef user fill:#1f2a3a,stroke:#58a6ff,color:#e6edf3
    classDef det fill:#1f3a2a,stroke:#3fb950,color:#e6edf3
    classDef model fill:#3a2a1f,stroke:#f0883e,color:#e6edf3
    classDef agent fill:#2d1f3a,stroke:#a371f7,color:#e6edf3
    K1[you]:::user
    K2[tool code, no model]:::det
    K3[sonnet, low thinking]:::model
    K4[main agent]:::agent
```

```mermaid
flowchart TD
    classDef user fill:#1f2a3a,stroke:#58a6ff,color:#e6edf3
    classDef det fill:#1f3a2a,stroke:#3fb950,color:#e6edf3
    classDef model fill:#3a2a1f,stroke:#f0883e,color:#e6edf3
    classDef agent fill:#2d1f3a,stroke:#a371f7,color:#e6edf3

    W["/wt new branch"]:::user --> C["candidate, footer log:new?"]:::det
    F["fresh pi in a task's worktree"]:::user --> H["hint only, footer log:T-42?"]:::det
    C --> L
    H --> L
    L["/log or log this"]:::user --> J["join or start T-42, link session"]:::det
    G["fork, clone, /wt move"]:::user --> P
    J --> P["pending, footer log:T-42"]:::det
    P --> S1["/log: one line from new messages"]:::model
    P --> A1["log this: agent writes the line"]:::agent
    C --> Q{"/wt done: log this work?"}:::user
    Q -- no --> X[nothing written]:::det
    Q -- yes --> CL
    P --> D{"/wt done or /log done"}:::user
    D --> CL["read all linked sessions, write JSON"]:::model
    CL --> V["check limits and secrets, retry once"]:::det
    V --> DN["status done, rename file, rewrite links"]:::det
    DN --> R["/review week, month, year"]:::user
    R --> RV["write summary and highlights"]:::model
    RV --> RF["reviews/2026-12.md"]:::det
```

## Session links

A session links to a task only through these paths:

| Path                                                      | Result                                                                                                 |
| --------------------------------------------------------- | ------------------------------------------------------------------------------------------------------ |
| `/log`, "log this", or `/log T-40`                        | Links this session                                                                                     |
| Fork, `/clone`, `/wt` move, or resume of a linked session | Joins the same task                                                                                    |
| A fresh session in a pending task's worktree              | Footer hint `log:T-42?` only. A bare `/log` joins that task                                            |
| A new branch worktree                                     | Candidate. `/log` or `/wt done` turns it into a task, as a child task when a linked session spawned it |

An existing branch, such as a branch for code review, never becomes a candidate.

## `/log`

`/log `, `/log done `, and `/log drop ` suggest pending tasks, most recently active first. Type part of a number or title to filter them.

```text
/log [arg]
  pending | off | done | drop | link   → subcommand
  T-40                                 → link this session to T-40 (reopens it if done), then log new work
  otherwise
    task = this session's pending task
        ?? the pending task of this worktree          (joined)
        ?? a new task, child of the spawner's task    (started)
    text given → add "- 2026-12-17 <text>"
    no text    → sonnet writes one line from the messages since the last log, or skips
```

## Close

```text
closeTask(T-42)
  refresh index
  read each linked session          # current branch only, user and assistant text
  writeClose → sonnet, low thinking # condenses first if over 400k chars
  apply the record                  # summary, outcome, open items, impact, tags, links, log sorted by date
  updateTask                        # rename to "T-42 <new title>.md" and rewrite every [[link]] in the vault
```

## Where data lives

```text
~/vault/obsidian/
├── work/T-42 <title>.md      # the task: frontmatter, Summary, Outcome, Open items, Log
├── work/Tasks.base           # Pending and Done tables in Obsidian
└── reviews/                  # 2026-W51.md, 2026-12.md, 2026.md
~/.local/state/pi-memory/index.db
  tasks, task_text            # rebuilt from task files
  sessions, messages          # user and assistant text of linked sessions only
  claims, candidates          # task numbers in use, new branch worktrees
```

The task files are the record. The index rebuilds from them, except for `candidates`.

## Events from `worktree.ts`

| Event                | Payload                                                                 | Memory does                                                                           |
| -------------------- | ----------------------------------------------------------------------- | ------------------------------------------------------------------------------------- |
| `worktree:created`   | `{ path, branch, spawned }`, only for a new branch                      | Sets the worktree of the moved session's task, or adds a candidate                    |
| `worktree:finishing` | `{ path, branch?, waitFor(job) }`, before `/wt done` removes the folder | Closes the worktree's task, or asks to log a candidate. `worktree.ts` waits for `job` |

## Code

```text
memory/
├── index.ts     # hooks, /log, /review, footer status, worktree events
├── tool.ts      # the memory tool
├── ops.ts       # link, log, close, review: shared by commands and tool
├── vault.ts     # task file parse, render, rename with link rewrite
├── db.ts        # SQLite index, search, claims, candidates
├── sessions.ts  # read pi session files
├── writer.ts    # sonnet prompts, JSON checks, secret block
└── time.ts      # spans and ISO week, month, year periods
```
