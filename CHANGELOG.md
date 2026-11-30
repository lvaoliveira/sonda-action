# Changelog

All notable changes to sonda-action. The format follows
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/), the versions
[semantic versioning](https://semver.org/) (see RELEASING.md).

## Unreleased

## 1.0.1 - 2026-11-30

### Changed

- `action.yml`'s name is "sonda static analysis" and its description is
  under 125 characters: what the GitHub Marketplace requires to list it.
  Nothing a workflow sees changes.

## 1.0.0 - 2026-11-30

### Added

- The action: installs a sonda release binary (checksum and build
  attestation verified), runs `sonda scan`, reads the JSON report for the
  quality gate and the measures, uploads the SARIF report to GitHub code
  scanning, writes a job summary and fails the job when the gate fails.
- Inputs `version`, `path`, `config`, `args`, `quality-gate`, `sarif`,
  `upload-sarif`, `verify-attestation`, `token`.
- Outputs `version`, `quality-gate-status`, `issues-total`, `issues-new`,
  `files-analyzed`, `analysis-duration`, `new-code`, `report-file`,
  `sarif-file`, `sarif-upload`.
- Linux (x86_64, arm64), macOS (Apple Silicon) and Windows (x86_64)
  runners; sonda 0.4.0 and later.
