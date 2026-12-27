# Public repository preparation

This package follows the supplied repository's organizational pattern. Its
research content, Python scripts, data statement, author attribution and MIT
license were not copied into this application repository.

Compared with the cleaned application project:

- All 39 Swift source files are retained.
- All seven deployment resources are retained under `src/PlantDiseaseDetector/`.
- The built-in leaf photograph and the button/function that loaded it are removed.
- Prefilled debugging login credentials are removed.
- The original API and update service addresses are replaced with configurable
  `Info.plist` keys. The API defaults to a placeholder; update checks default to disabled.
- The historical download URL is replaced with an example URL.
- The developer signing-team identifier is cleared.
- README files, data availability, rights notice, ignore rules, upload instructions
  and a deployment-model checksum manifest are added.

Inference modules and retained model bytes are unchanged. The existing model
resource paths remain local to the application project. There are no study
image files, annotation datasets or experimental result files in the package.

The folder layout, Xcode project syntax, resource references, model checksums,
ignore rules and archive integrity were checked. Xcode compilation and iPhone
execution were not performed in the preparation environment.
