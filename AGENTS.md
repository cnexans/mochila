# Development in Mochila

- Check the current branch and status before starting. Preserve unrelated edits.
- Carlos wants a local commit for each logical coding step, including its regression tests. Review the diff and commit the selected files before starting the next step or a long test run. Keep fixes in subsequent commits. Do not push without authorization.
- For Lecturas, run `scripts/review-step.sh` from lecturas after each step. Use `scripts/review-step.sh full` for a full round on a Mac with the simulators and Android SDK. See e2e-artifacts/reviews for logs by commit.
- Review the actual change against docs/SPEC.md, inspect failing tests and check that existing behavior is preserved. Do not regenerate expected outputs to hide a regression. Record failed, blocked and skipped checks separately. Recheck git status before handing off.
- Feature parity is a rule. A feature for people ships on every platform of the app (Lienzo: Mac, iPad, Android and web) in the same release: create, edit and view, with tests on each one. If a platform cannot have it (for example, a browser cannot run the CLI) or Carlos agrees to leave it for later, record the gap in the app's docs (Lienzo: lienzo/docs/PARITY.md) and mention it when handing off.
