# 11_build_awards.R — dataset analítico da Semana 4 (gate G3 de docs/10_estimation_plan.md): eventos decisórios
# (R/awards_rules.R) + revisão manual opcional + deflação pelo IPCA + per capita + log (R/awards_dataset.R).
# Só lê o banco. NÃO estima nada.
#
# Saídas:
#   sem --freeze (padrão): data/interim/awards_v0.parquet (+ .sha256) e docs/11_awards_data_card.md marcado "v0 — pré-G1"
#   com --freeze:          data/processed/awards.parquet  (+ .sha256) e docs/11_awards_data_card.md marcado "v1 congelado"
#   (data/ não é versionado; o data card só tem contagens.)
# Use --freeze SOMENTE depois de o pesquisador declarar o G1 (docs/07) e registrar isso no docs/decisions_log.md.
#
# Uso (Terminal/Background Job; precisa de data/stjmd.duckdb com as tabelas do passo 07):
#   Rscript scripts/11_build_awards.R
#   Rscript scripts/11_build_awards.R --reviewed=data/annotations/w3_documentos_VG.csv --key=data/annotations/w3_chave_documentos.csv
#   Rscript scripts/11_build_awards.R --ipca=data/raw/ipca/<arquivo>.csv --base=202512 [--freeze]
# Idempotente: sobrescreve as saídas.
suppressPackageStartupMessages({ library(dplyr); library(purrr); library(stringi); library(readr); library(tibble); library(tidyr); library(DBI); library(duckdb); library(digest) })
root <- Sys.getenv("STJMD_ROOT", unset = "."); args <- commandArgs(trailingOnly = TRUE)
for (f in c("validity_metrics", "awards_rules", "awards_dataset")) source(file.path(root, "R", paste0(f, ".R")))
opt <- function(name, default = NULL) { v <- args[startsWith(args, paste0("--", name, "="))]; if (length(v)) sub("^--[^=]+=", "", v[1]) else default }
freeze <- "--freeze" %in% args
base_month <- opt("base", "202512")   # docs/10 §9, item 1

# --- IPCA: o arquivo mais recente de data/raw/ipca/ (R/fetch_ipca.R), salvo --ipca= ---------------------------------------
ipca_file <- opt("ipca", NULL)
if (is.null(ipca_file)) {
  cand <- sort(list.files(file.path(root, "data/raw/ipca"), "^ipca_1737_v2266_\\d{8}[.]csv$", full.names = TRUE))
  if (!length(cand)) stop("Nenhum IPCA em data/raw/ipca/. Rode: Rscript R/fetch_ipca.R")
  ipca_file <- tail(cand, 1)
}
ipca <- read_csv(ipca_file, show_col_types = FALSE, col_types = "cd")
ipca_sha <- digest(ipca_file, algo = "sha256", file = TRUE)
meta_json <- sub("[.]csv$", ".meta.json", ipca_file)
if (file.exists(meta_json)) {
  rec <- jsonlite::read_json(meta_json)$sha256
  if (!is.null(rec) && !identical(rec, ipca_sha)) stop("SHA-256 do IPCA não confere com ", basename(meta_json), ": o arquivo bruto foi alterado.")
}

# --- banco -----------------------------------------------------------------------------------------------------------------
db <- file.path(root, "data/stjmd.duckdb")
if (!file.exists(db)) stop("Banco não encontrado: ", db, ". Este script roda na máquina do autor, depois de scripts/07_ingest_texts.R (o banco não é versionado).")
con <- dbConnect(duckdb(), db, read_only = TRUE); on.exit(try(dbDisconnect(con, shutdown = TRUE), silent = TRUE), add = TRUE)
need <- c("selected_docs", "money_candidates", "doc_outcomes", "doc_origin")
miss <- need[!map_lgl(need, ~ dbExistsTable(con, DBI::Id(schema = "stg", table = .x)))]
if (length(miss)) stop("Tabelas ausentes em stg: ", paste(miss, collapse = ", "), " — rode scripts/07_ingest_texts.R.")
q <- function(tbl) as_tibble(dbGetQuery(con, sprintf("SELECT * FROM stg.%s", tbl)))
docs <- q("selected_docs"); cands <- q("money_candidates"); outc <- q("doc_outcomes"); og <- q("doc_origin")
invisible(try(dbDisconnect(con, shutdown = TRUE), silent = TRUE))
inputs <- tibble(tabela = paste0("stg.", need), linhas = c(nrow(docs), nrow(cands), nrow(outc), nrow(og)))
cat(sprintf("selecionados: %d | candidatos: %d | desfechos: %d | origem: %d\n", nrow(docs), nrow(cands), nrow(outc), nrow(og)))

# --- eventos, revisão, deflação ---------------------------------------------------------------------------------------------
events <- build_award_events(cands, outc, docs, og)
note <- "Extração automática (`fonte_valores = automatico`)."; n_fora <- NULL
rv_path <- opt("reviewed", NULL)
if (!is.null(rv_path)) {
  key <- read_annotation_csv(opt("key", file.path(root, "data/annotations/w3_chave_documentos.csv")))
  rv <- read_annotation_csv(rv_path) |> left_join(select(key, item_id, seq_documento), by = "item_id") |> mutate(seq_documento = as.numeric(seq_documento))
  events <- apply_reviewed(events, rv); n_fora <- attr(events, "n_revisados_fora")
  note <- sprintf("Extração automática com revisão manual sobreposta a %d documentos (`%s`).", sum(events$fonte_valores == "revisado"), basename(rv_path))
}
gap <- missing_ipca_months(events, ipca)
if (length(gap)) stop("IPCA sem os meses de publicação ", paste(gap, collapse = ", "), ". Atualize com Rscript R/fetch_ipca.R ou passe --ipca=.")
awards <- build_awards_dataset(events, ipca, base_month)

# --- gravação -------------------------------------------------------------------------------------------------------------------
out <- if (freeze) file.path(root, "data/processed/awards.parquet") else file.path(root, "data/interim/awards_v0.parquet")
if (freeze) message("--freeze: gravando o dataset v1 congelado. Confirme que o G1 foi declarado e registrado no docs/decisions_log.md.")
write_awards_parquet(awards, out)
sha <- digest(out, algo = "sha256", file = TRUE)
writeLines(sprintf("%s  %s", sha, basename(out)), paste0(out, ".sha256"))
commit <- tryCatch(suppressWarnings(system2("git", c("-C", shQuote(root), "rev-parse", "--short", "HEAD"), stdout = TRUE, stderr = FALSE)), error = function(e) NA_character_)
dirty <- tryCatch(length(suppressWarnings(system2("git", c("-C", shQuote(root), "status", "--porcelain", "--", "R", "scripts"), stdout = TRUE, stderr = FALSE))) > 0, error = function(e) FALSE)
commit <- if (length(commit) && !is.na(commit[1]) && is.null(attr(commit, "status"))) paste0(commit[1], if (dirty) " + alterações não commitadas em R/ ou scripts/" else "") else "desconhecido"

card <- awards_data_card(awards, list(frozen = freeze, git_commit = commit, generated = Sys.Date(), db_note = note, inputs = inputs,
                                      ipca_file = sub(paste0("^", root, "/?"), "", ipca_file), ipca_sha256 = ipca_sha,
                                      parquet_path = sub(paste0("^", root, "/?"), "", out), parquet_sha256 = sha, n_revisados_fora = n_fora))
card_path <- file.path(root, "docs/11_awards_data_card.md")
writeLines(card, card_path, useBytes = TRUE)
cat(sprintf("\n%d eventos | população de análise: %d | %s\nParquet: %s\nSHA-256: %s\nData card: %s\n",
            nrow(awards), sum(awards$na_populacao), if (freeze) "v1 CONGELADO" else "v0 pré-G1 (não congelado)", out, sha, card_path))
