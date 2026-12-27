# Configuration and model resources

The runtime application configuration is
`src/PlantDiseaseDetector/Info.plist`. The optional XcodeGen configuration is
`src/PlantDiseaseDetector/project.yml`.

The service keys are `APIBaseURL` and `UpdateManifestURL`. The public API URL
is a placeholder. The update-manifest setting is empty, so automatic update
checking is disabled until a valid URL is configured. Backend services are
not included. Use guest mode for local image inference.

`model_manifest.json` records the seven deployment resources under
`src/PlantDiseaseDetector/`, their file sizes and individual SHA-256 checksums.
Its `resource_base` is relative to the repository root. The manifest documents
the bundled resources; it does not override constants in the Swift source or
load models at runtime.

Keep model directory names and their internal files unchanged. The Xcode
project and `project.yml` both reference the same model resources. Select your
own signing team in Xcode; the original developer team is not included.
