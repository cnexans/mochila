# Lecturas · publication review

The app stores imported copies, metadata, highlights, notes and reading positions locally. The user initiates exports and transfers to Libreta. No account, advertising SDK, analytics SDK or developer backend is used. The separate marketing site has its own optional analytics configuration.

- Apple App Privacy draft — no data collected by the developer, no tracking.
- Google Play Data safety draft — no developer collection or sharing. The manifest omits INTERNET and sets allowBackup to false. The user chooses any external recipient.
- Before submission, review the signed build and its dependencies. Verify the privacy and support URLs after deployment, supply the publisher contact and select the price. Complete age and distribution questionnaires in the consoles. Do not use release_notes.next.txt for an initial release.
- Review screenshots for content rights, device fit and UI changes before uploading. English graphics describe the Spanish interface.

Evidence comes from lecturas/App/project.yml, lecturas/android/app/src/main/AndroidManifest.xml, lecturas/scripts/netguard.sh and the working source under lecturas/Sources. No store submission is performed by this kit.
