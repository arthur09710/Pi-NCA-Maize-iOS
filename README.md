# Pi-NCA Maize Foliar Disease iOS Application

This repository provides the iOS application source code and deployment model files for maize foliar disease detection, lesion segmentation and severity estimation with Pi-NCA. The application processes northern corn leaf blight, gray leaf spot and maize white spot.

The repository is provided as supporting source material for a research publication. Study images, expert annotations, dataset partitions, severity reference labels and experimental result files are not included. Public visibility does not grant an MIT or other open-source license; see [LICENSE](LICENSE).

## Repository contents

```text
.
├── README.md
├── LICENSE
├── .gitignore
├── .gitattributes
├── config/
│   ├── README.md
│   └── model_manifest.json
├── data/
│   └── README.md
├── docs/
│   ├── GITHUB_UPLOAD.md
│   └── RELEASE_NOTES.md
└── src/
    └── PlantDiseaseDetector/
        ├── PlantDiseaseDetector.xcodeproj/
        ├── project.yml
        ├── Info.plist
        ├── PlantDiseaseDetectorApp.swift
        ├── ContentView.swift
        ├── Camera/
        ├── Inference/
        ├── Managers/
        ├── Models/
        ├── Networking/
        ├── Queue/
        ├── Storage/
        ├── Views/
        ├── Assets.xcassets/
        ├── YOLO11s.mlpackage/
        ├── NCA.mlpackage/
        ├── SAMEncoder.mlmodelc/
        ├── SAMDecoder.mlmodelc/
        └── SeverityModels/
            ├── SeverityLabel0.mlmodelc/
            ├── SeverityLabel1.mlmodelc/
            └── SeverityLabel2.mlmodelc/
```

All application source and deployment model files are located under `src/PlantDiseaseDetector/`. Each Core ML package or compiled model is a directory; preserve its complete contents and relative paths.

## Data availability

The study datasets are not publicly available in this repository. The `data/` directory contains an availability statement only. No leaf photographs, pseudo-masks, expert masks, reference ratings or sample-level data files are bundled. The app icon and accent color are interface assets, not research samples.

The `.gitignore` file excludes local study data, predictions, exports, logs, build products and personal Xcode settings. It intentionally permits the deployment models under `src/` so that code and model resources can be uploaded together.

## Application workflow

1. Import or capture an image supplied by the user.
2. Extract the leaf region using the SAM encoder and decoder resources.
3. Process the leaf segments with YOLO11s and Pi-NCA to obtain lesion predictions.
4. Derive lesion traits and apply the disease-specific severity models.
5. Display results and optionally save them locally or use configured backend services.

The source includes camera capture, photo-library import, foreground/background job handling, local history, export, service login/upload, settings and NCA controls. The built-in study photograph and its sample button have been removed from this public version. No prediction algorithm, model weight or inference threshold was changed for this repository preparation.

This is the application/deployment implementation. Model-training scripts, raw training checkpoints and the study evaluation datasets are not part of this application repository.

## Environment and build

- macOS with Xcode capable of opening the supplied project and building the included Core ML resources.
- The existing project declares iOS 16.0 as the deployment target and Swift 5.9 as the Swift language setting.
- A signing team and a suitable bundle identifier must be selected by the person building the app.
- An iPhone is needed to exercise the camera workflow. Inference uses Apple's Core ML APIs and the supplied model resources.

This is a native Swift application. It does not use the Python training environment or `requirements.txt` from the example repository used as a layout reference. `project.yml` is an optional XcodeGen project specification; it is not required when opening the supplied `.xcodeproj` directly.

### Build steps

1. Download or clone the complete repository, including the model directories.
2. Open `src/PlantDiseaseDetector/PlantDiseaseDetector.xcodeproj` in Xcode.
3. Select the application target, configure Signing & Capabilities, and select your development team. Set a bundle identifier appropriate for your account.
4. Select an iPhone and build/run the application.
5. Use the guest-mode entry on the login screen for the local workflow, then capture a photo or select your own image from the photo library.

The project's resource phase contains the YOLO11s, NCA, SAM encoder/decoder and three severity models. The three severity models are referenced individually so that the existing `Bundle.main` resource lookup can locate them. `project.yml` records the same model resources.

## Optional backend configuration

Local inference is available through guest mode. Authentication, task management, uploading and update checks require a compatible backend, which is not included in this repository.

The public version contains no prefilled login account or password. The original service addresses and developer signing-team identifier have been removed. Configure these keys in `src/PlantDiseaseDetector/Info.plist` only when connecting your own service:

| Key | Public default | Purpose |
| --- | --- | --- |
| `APIBaseURL` | `https://example.invalid` | Base URL for the application's existing service API |
| `UpdateManifestURL` | Empty | Optional update-manifest URL; an empty value disables update checking |

If regenerating the project with XcodeGen, update the corresponding properties in `project.yml` as well. A backend must implement the API expected by `Networking/APIClient.swift`; changing a URL alone does not provide that backend.

## Deployment model resources

| Resource | Use |
| --- | --- |
| `YOLO11s.mlpackage` | Lesion detection |
| `NCA.mlpackage` | Pi-NCA recurrent lesion segmentation |
| `SAMEncoder.mlmodelc` and `SAMDecoder.mlmodelc` | Leaf extraction |
| `SeverityModels/SeverityLabel0.mlmodelc` | NCLB severity estimation |
| `SeverityModels/SeverityLabel1.mlmodelc` | GLS severity estimation |
| `SeverityModels/SeverityLabel2.mlmodelc` | MWS severity estimation |

The included files are the deployment resources from the cleaned application project. Their bytes were preserved. File sizes and SHA-256 checksums are listed in `config/model_manifest.json`; these checksums identify resources and are not experimental accuracy results.

## Uploading to GitHub

Unzip the release and upload the contents of this repository directory, rather than uploading only the outer ZIP. See [the upload instructions](docs/GITHUB_UPLOAD.md). The YOLO weight file exceeds GitHub's browser upload limit; use GitHub Desktop or Git to upload the complete repository without splitting or renaming the model files.

## Rights and reuse

All rights to original material are reserved by the respective copyright holder or holders. This repository is intended for inspection alongside the research publication. No MIT license is granted. Commercial use requires prior written authorization from the relevant copyright holder or holders, and other reuse beyond rights provided by law or GitHub's platform terms requires separate permission. See [LICENSE](LICENSE).

Third-party software and model components remain subject to their applicable licenses and notices. This repository's rights statement does not replace those terms or authorize rights that the original application authors do not hold. No dataset release, future data-release date or publication DOI is asserted here.

## Validation of this repository package

The package was checked for project-file syntax, resource paths, agreement between the Xcode project and `project.yml`, retained model integrity and exclusion of study data and embedded debugging credentials. An Xcode build and iPhone execution were not performed in the preparation environment.
