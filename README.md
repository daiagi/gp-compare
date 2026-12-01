# gp-compare

Compare any two Gray Paper versions side by side, rendered, with the changes highlighted:
removed in red on the left, added in green on the right. Live at **https://gpdiff.dev**.

```
https://gpdiff.dev/?left=v0.7.2&right=v0.8.0
https://gpdiff.dev/?pr=590                      # a PR against the commit it branched from
https://gpdiff.dev/?left=main&right=8c305b5
https://gpdiff.dev/?pr=590&change=3             # open at a given change
https://gpdiff.dev/?left=main&right=alice:fix   # a branch on alice's fork
```

A version can be a tag, branch or commit of gavofyork/graypaper; `pr/N`, the head of a pull
request, open or closed; `pr/N-base`, the commit that pull request branched from; or
`owner:branch` or `owner:commit` on a fork at `github.com/<owner>/graypaper`. You can also paste a
GitHub link to a branch, commit or pull request. Releases load at once. Anything else is built the
first time someone asks for it (about 30 seconds), then cached. A branch link shows whatever the
branch points to now, so link to a commit if the comparison must not change.

- Both sides scroll together on the same content; Shift + wheel scrolls one side alone.
- `]` / `n` and `[` / `p` jump between changes; the URL follows, so it can be share## Preview your own Gray Paper change

You can see how your change renders against `main` before you open the pull request.

If you have pushed the change to your fork, open
`https://gpdiff.dev/?left=main&right=<you>:<branch>`. The fork has to be named `graypaper` and
forked from gavofyork/graypaper.

If the change is only on your machine, run the server (see [Run it yourself](#run-it-yourself)).
Commit the change in your Gray Paper clone, then copy the branch into the clone the server builds
from, `workspace/graypaper` (created on the first build):

```sh
git -C workspace/graypaper fetch ~/graypaper my-fix:my-fix
```

Then open `http://localhost:5174/?left=main&right=my-fix`. Only committed work shows up. Each
build checks out the commit it builds in `workspace/graypaper`, so don't edit files there.

After you open the pull request, reviewers see the same comparison at `https://gpdiff.dev/?pr=N`.

pen, `https://gpdiff.dev/?pr=N` shows reviewers the same comparison.

## What counts as a change

Only what reads differently on the page, where the TeX source changed too. Not marked: reflowed
text, line breaks and hyphenation, punctuation on its own, renumbered equations and references,
and source edits that render the same. `N` → `N₁` marks only the `1`.

## Run it yourself

```sh
npm install
npm run server     # API and builds on :8787 (needs Docker, git, jq, curl)
npm run dev        # app on :5174
```

`src/core` holds the comparison without any UI. It needs only each version's PDF text, synctex
JSON and TeX sources, so another Gray Paper viewer can reuse it.
