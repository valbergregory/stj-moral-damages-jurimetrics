# Gatekeeping the Quantum: How Brazil's Superior Court of Justice Reviews Moral-Damages Awards

Research compendium (R + DuckDB) for a jurimetrics / law-and-economics study of moral-damages
(*dano moral*) awards in decisions of Brazil's Superior Court of Justice (STJ). The corpus is
built only from official open data: full texts and metadata of decisions published in the DJe,
selected by CNJ subject codes (TPU). The main topic is undue registration in credit-default
databases (*negativação*, TPU family 6226); the control topic is denial of health-plan coverage
(TPU 6233/12486). Monetary expressions are extracted from the texts, classified by category,
procedural stage and direction, and checked against manual annotation before any use.

## Research questions
1. Which factors explain the variation of moral-damages awards in cases reaching the STJ?
2. Do persistent differences between courts of origin survive controls for case characteristics?
3. Does the STJ reduce or amplify the dispersion of awards?
4. Which factors are associated with STJ intervention in the quantum?
5. Does the case law show convergence, structural breaks or real inflation of awards?
6. Can predictive models estimate award ranges with adequate calibration without hiding legal uncertainty?

The pre-specified analysis plan is in `docs/10_estimation_plan.md`; the selection protocol
(unit of analysis, inclusion and exclusion criteria, consistency rules) is in
`docs/02_selection_protocol.md`.

## Data and sources
| Source | Body | Content | Period | Link |
|---|---|---|---|---|
| Open Data Portal — "Íntegras de Decisões Terminativas e Acórdãos do Diário da Justiça" | STJ | daily ZIP of full texts + JSON of metadata (document id, class, rapporteur, dates, outcome, TPU subjects) | 2021-01-04 onwards, updated daily | https://dadosabertos.web.stj.jus.br/ |
| Open Data Portal — "Precedentes qualificados" | STJ | `temas.csv` (repetitive themes, controversies, IAC, PUIL, SIRDR) | downloaded 2026-09-04 | same portal |
| Open Data Portal — "Acervo em tramitação" | STJ | daily snapshot of pending cases (origin court, UF, CNJ number) | replaced daily by the portal; archived by `scripts/02b_snapshot_tramitando.R` | same portal |
| Open Data Portal — "Espelhos de acórdãos" | STJ | monthly JSON per panel/section | 2022-05 onwards | same portal |
| SIDRA table 1737, variable 2266 (IPCA index) | IBGE | monthly price index used for deflation | 1979-12 onwards | https://apisidra.ibge.gov.br |
| Unified subject table (TPU) | CNJ | subject codes and hierarchy | downloaded 2026-09-04 | https://dpj.cnj.jus.br/sgt/api/v1.0/assuntos.csv |

STJ datasets are licensed CC BY; IBGE and CNJ tables are public data. Every raw file is listed
with URL, license, size, SHA-256 and download date in `data/raw/MANIFEST.csv`
(`scripts/99_manifest.R`). The source audit, including the metadata schema drift across years
and the sources that were discarded (DataJud API, STJ case lookup blocked by `robots.txt`), is in
`docs/01_source_audit.md`. No commercial databases are used and no access restrictions are
circumvented.

## Repository structure
```
R/            pure functions: extract_money.R, extract_origin.R, tpu_codes.R, build_sample_corpus.R,
              fetch_ipca.R, annotation_sampling.R, annotation_vocab.R, validity_metrics.R,
              awards_rules.R, feasibility.R
scripts/      numbered entry points (00 CKAN inventory ... 10 feasibility, 90 export, 99 manifest)
sql/          schema.sql — DuckDB schema
config/       sample_days.txt — pilot sample days
data/raw/     versioned: MANIFEST.csv, CHECKSUMS.sha256, CKAN package descriptions, cnj_assuntos.csv,
              ipca/, stj_precedentes/temas.csv, data dictionaries from the portal
              not versioned: text ZIPs, metadata JSON, pending-docket snapshots
data/interim, data/processed, data/annotations, data/*.duckdb   not versioned
docs/         01 source audit · 02 selection protocol · 03 candidate topics · 04 architecture
              05 pilot extraction · 06 metadata census · 08 text ingest · 10 estimation plan
              COMO_ANOTAR.md (annotation guide) · RUNBOOK.md · data_dictionary.md · decisions_log.md
tests/        testthat; fixtures are synthetic (no STJ text, no names)
logs/         run logs (counts only) and sessionInfo
_targets.R    targets pipeline (sources, sample corpus, pilot extraction)
renv.lock     pinned packages (R 4.4.3)
```

### Database (DuckDB, `data/stjmd.duckdb`, local)
Schemas and main tables from `sql/schema.sql`:
- `raw.files`, `raw.cnj_assuntos`, `raw.ipca`, `raw.precedentes_temas` — immutable inputs.
- `stg.documents`, `stg.document_text`, `stg.document_subjects`, `stg.cases`, `stg.ingest_log`,
  `stg.selected_docs` — one row per published document / per case.
- `stg.money_candidates`, `stg.doc_outcomes`, `stg.doc_origin`, `stg.document_topics` — extractor
  outputs (every monetary expression with category, stage, direction and ambiguity flags).
- `stg.award_events` — one row per decision event after consistency rules and review.
- `ann.money_annotations`, `ann.document_annotations` — manual annotation.
- `res.model_runs` — model metadata (commit, seed, metrics).

Keys: `seq_documento` (published document) and `numero_registro` (case at the STJ). Field
definitions, extractor labels and annotation files: `docs/data_dictionary.md`.

## How to reproduce
Requires R 4.4.3 and `renv::restore()`. Optional environment variable `STJMD_ROOT` (project
root when running from elsewhere). Full order, inputs, outputs and run times: `docs/RUNBOOK.md`.
```bash
Rscript scripts/00_inventory_ckan.R          # CKAN inventory
Rscript scripts/01_download_sample.R         # sample days (config/sample_days.txt) + SHA-256
Rscript R/fetch_ipca.R                       # IPCA raw file + meta.json
Rscript scripts/02_download_metadata_all.R   # all daily metadata
Rscript scripts/05_metadata_census.R         # census by TPU family -> docs/06
Rscript scripts/06_download_texts_all.R      # all text ZIPs
Rscript scripts/07_ingest_texts.R            # texts of the selected topics + extraction -> docs/08
Rscript scripts/08_annotation_sample.R       # stratified, seeded annotation sample
Rscript scripts/09_check_annotation.R        # checks the filled annotation sheets
Rscript scripts/04_validity_metrics.R        # extraction validity metrics -> docs/07
Rscript scripts/10_feasibility.R             # counts per model (gate G4), --stan-test optional
Rscript scripts/99_manifest.R                # data/raw/MANIFEST.csv
Rscript -e "testthat::test_dir('tests/testthat')"
Rscript -e "targets::tar_make()"
```

## License and citation
Code: MIT ([LICENSE](LICENSE)). Documentation and study materials: CC BY 4.0. Third-party data
redistributed in `data/raw/` keep their original licenses ([LICENSING.md](LICENSING.md)).
Citation metadata: [CITATION.cff](CITATION.cff).
