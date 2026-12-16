# Pipeline report, week 50

Memos got through the pipeline in a median of **14 s**, down from 19 s. One step still holds most of the wait.

> **Act is the slow step.** It takes 8.1 s of the 14 s and its tail reaches 31 s when the agent runs a long search.

## Where the time goes

![Bar chart of the median seconds per step](iris-image:steps "Median seconds per step, week 50. Act is more than half of the total.")

| Step       | Median | Slowest | Share |
| ---------- | -----: | ------: | ----: |
| Upload     |  1.4 s |   3.0 s |   10% |
| Transcribe |  4.2 s |   9.5 s |   30% |
| Act        |  8.1 s |    31 s |   58% |
| Notify     |  0.9 s |   1.6 s |    2% |

## Findings

1. **Transcripts, fixed.** Segments are transcribed while the recording is still running, so the last one is the only wait.
2. **Long searches, open.** A search that runs past 20 s is the whole tail. The builder agent can cut it short.
3. **Notifications, watching.** The reports sender delivers within 1 s; nothing to change.

### Next

- [x] Transcribe while recording
- [ ] Cap a search at 20 s
- [ ] Count failed memos per day

The figures come from the step timeline of each memo:

```bash
make logs | grep step.done | jq -s 'group_by(.step) | map({step: .[0].step, n: length})'
```
