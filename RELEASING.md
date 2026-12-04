# Releasing Beemr

Every release, in this order:

1. **Update "How it works" and the tour.** Edit `Guide.flows` and `Guide.version` in `Sources/Beemr/UI/GuideView.swift`, and `Tour.steps` in `Sources/Beemr/UI/Tour.swift` (mark any new control with `.tourTarget(...)`). Keep each flow to five steps or fewer. Bumping `Guide.version` makes the tour show once more for everyone on their next launch.
2. Update `INSTALL.md` and `README.md` for anything a teammate would notice.
3. Bump the version shown in the sidebar footer (`CreditFooter` in `MainView.swift`).
4. Build with `scripts/build-app.sh`, install, and test the new flow once by hand.
5. Before pushing the public repo, run the leak scan: no OAuth client ID or secret, no full surname, no personal email.
6. Zip the app for the team (`ditto -c -k --keepParent /Applications/Beemr.app Beemr.zip`) and share it privately. Never attach it to a public release.
