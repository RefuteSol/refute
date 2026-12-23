# Refute

Refute looks for a sequence of transactions that breaks a promise about a program. It runs the program's own code and cuts what it finds down to the steps that matter. It works on programs written in Lean with lean-svm. The example is the governance program of percolator-lean, commit f79aa6a.

## Run it

You need Lean 4.36.0, Python 3, a checkout of percolator-lean and one of ripsolve.

    cd percolator-lean && lake build Percolator.GovernanceModule && cd ..
    export PROJECT=/path/to/percolator-lean RIPSOLVE=/path/to/ripsolve LEAN_BIN=/path/to/lean/bin
    python3 build.py                     # builds out/original/break
    out/original/break 20000 1           # tries 20,000 transactions with seed 1
    python3 sweep.py 20000 voteTallyS    # removes each check in voteTallyS and searches

## Results so far

57 checks were removed one at a time, with 20,000 transactions and one seed for each. 17 removals led to an attack. All 17 were rejected when replayed on the original program. `results.json` has every case. For one of them, the time lock on coins, the site shows a run with seed 3, because its attack is shorter.

## Limits

- Nothing found is not a proof.
- The search and the promises were improved while testing on this program. Expect a lower rate on others.
- Two attacks written by hand break the model but were missed by the final search: closing a passed proposal, and closing a vote record to vote again.
- Accounts, transactions and promises are described by hand in `lean/Gov.lean`. FinalizeProposal's own checks and VetoProposal are not tested.
- One instruction per transaction. No fees.

## Files

`lean/Search.lean` is the search and knows nothing about Solana. `lean/Svm.lean` runs a transaction. `lean/Gov.lean` holds the people, transactions and promises.

`lean/Mem.lean` and parts of `build.py` come from ripsolve by Anatoly Yakovenko, Apache License 2.0. He is not involved in this project.

## The site

`site/index.html` is the whole site in one file. Its data comes from the searches above.

## Credits

Refute is an independent project. It runs on [lean-svm](https://github.com/aeyakovenko/lean-svm), uses parts of [ripsolve](https://github.com/aeyakovenko/ripsolve) and is tested on [percolator-lean](https://github.com/aeyakovenko/percolator-lean), all by Anatoly Yakovenko under the Apache License 2.0. He is not involved in this project and has not endorsed it.
