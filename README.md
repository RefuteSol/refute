# Refute

Refute looks for a sequence of transactions that breaks a promise about a program. It runs the program's own code and cuts what it finds down to the steps that matter. It works on programs written in Lean with lean-svm. It has been run on three programs: the governance program of percolator-lean, commit f79aa6a; the bonding curve example of lean-svm, commit 82b05a6, in `curve/`; and the lending market example of lean-svm, in `lending/`.

## Run it

You need Lean 4.36.0, Python 3, a checkout of percolator-lean and one of ripsolve.

    cd percolator-lean && lake build Percolator.GovernanceModule && cd ..
    export PROJECT=/path/to/percolator-lean RIPSOLVE=/path/to/ripsolve LEAN_BIN=/path/to/lean/bin
    python3 build.py                     # builds out/original/break
    out/original/break 20000 1           # tries 20,000 transactions with seed 1
    python3 sweep.py 20000 voteTallyS    # removes each check in voteTallyS and searches

## Results so far

### Governance program

57 checks were removed one at a time. 23 removals led to an attack. All 23 were rejected when replayed on the original program, each with the error of the check that was removed. `results.json` has every case.

- Round 1, 22 December: 20,000 transactions and one seed for each check. 17 attacks. For one of them, the time lock on coins, the site shows a run with seed 3, because its attack is shorter.
- Round 2, 23 December: the attacker got a second escrow and a realm of her own for a worthless coin, her forged escrow got a far unlock slot, and the search tells reopened vote records apart. With up to 30,000 transactions and seeds 1 and 2, this found 6 of the attacks that round 1 missed. They have `"round": 2` in `results.json`. The other checks have not all been run again with this version, so their numbers are from round 1.

On the original program, 80,000 transactions with each round's attacker found nothing. After that, only the way the search tells vote records apart was changed.

### Bonding curve

43 checks were removed one at a time in a first pass. 8 removals led to an attack, each within 1,000 transactions. All 8 were rejected when replayed on the original program at the step that uses the removed check. The original itself: 40,000 transactions, nothing found. `curve/results.json` has every case.

- The search is the same as for the governance program. `curve/Search.lean` only adds a way to report progress. The accounts, transactions and promises in `curve/World.lean` are new. Two promises were corrected while testing on the original, because they counted coins that Mallory paid for and gave to Alice as a broken promise.
- Checks 0 to 6 had 10,000 transactions with each of seeds 1 and 2. Checks 7 to 42 had 4,000 with seed 1. Longer runs may find more.
- A check that joins several conditions counts once for each condition.
- This is an example program. It is not the code of any launchpad.

To run it, with the same settings as above:

    python3 curve/build.py
    curve/out/original/break 20000 1
    python3 curve/sweep.py 4000 handleSell

### Lending market

A collateralized lending market (`Examples.Lending` in lean-svm), in `lending/`: deposit collateral, borrow against it up to a loan-to-value limit, repay, and liquidate underwater loans. The accounts, transactions and promises are described in `lending/World.lean`; the search is the same one used for the other programs.

Removing checks one at a time across all 60 of the program's checks, the search found six attacks, each within a few hundred transactions and each replayed on the original market and rejected at the removed check:

- With the loan-to-value check gone: a loan owing 925,000,000 coins against 1 unit of collateral.
- With the owner check on a loan gone: one wallet borrowing against another wallet's loan.
- With a deposit's vault or token-program check gone: collateral credited to a loan that never reached the vault.
- With a repayment's vault or token-program check gone: the loan vault drained or left short.

The original market, with every check in place, blocked all six, and 40,000 transactions against it found nothing. `lending/results.json` has every case.

## Limits

- Nothing found is not a proof.
- The search and the promises were improved while testing on this program. Expect a lower rate on others.
- On the governance program, 34 removals led to nothing. Many of those checks repeat something that another check, the token program or Solana enforces. The rest may have attacks that the search misses.
- Accounts, transactions and promises are described by hand in `lean/Gov.lean`. The bonding curve is described in `curve/World.lean`. FinalizeProposal's own checks and VetoProposal are not tested.
- One instruction per transaction. No fees.

## Files

`lean/Search.lean` is the search and knows nothing about Solana. `lean/Svm.lean` runs a transaction. `lean/Gov.lean` holds the people, transactions and promises.

`lean/Mem.lean` and parts of `build.py` come from ripsolve by Anatoly Yakovenko, Apache License 2.0. He is not involved in this project.

## The site

`site/index.html` is the whole site in one file. Its data comes from the searches above.

## Credits

Refute is an independent project. It runs on [lean-svm](https://github.com/aeyakovenko/lean-svm), uses parts of [ripsolve](https://github.com/aeyakovenko/ripsolve) is tested on its bonding curve example and on [percolator-lean](https://github.com/aeyakovenko/percolator-lean), all by Anatoly Yakovenko under the Apache License 2.0. He is not involved in this project and has not endorsed it.
