# awards_dataset.R — dataset analítico da Semana 4 (gate G3 de docs/10_estimation_plan.md): a partir dos eventos de
# R/awards_rules.R, acrescenta valores reais (IPCA), per capita (docs/02 regra 3) e log; monta o data card.
# Funções puras (sem banco, sem I/O de arquivo, exceto write_awards_parquet()); o script scripts/11_build_awards.R faz o I/O.
# Testes: tests/testthat/test-awards_dataset.R, só com fixtures sintéticas.
#
# Dependências: R/awards_rules.R (VALOR_COLS, add_real_values, analysis_population, attrition_table) e
# R/validity_metrics.R (md_table).
suppressPackageStartupMessages({ library(dplyr); library(purrr); library(tibble) })

AWARDS_SCHEMA_VERSION <- "1.0"

# colunas de identificação e covariáveis, na ordem do data card; o restante segue depois
AWARDS_ID_COLS <- c("seq_documento", "event_k", "numero_registro", "materia", "ano", "data_publicacao", "classe", "tipo_documento",
                    "resultado_stj", "sumula7", "alterou_stj", "origem_tipo", "origem_uf", "origem_conhecida",
                    "per_capita", "n_vitimas", "autor_pj", "incluir", "motivo_exclusao", "ambiguo", "motivos_ambiguidade",
                    "evento_primario", "fonte_valores")

# --- 1. per capita (docs/02 regra 3) -------------------------------------------------------------------------------------
# Valor por vítima: o próprio valor se o texto já o fixa por vítima (`per_capita`); valor / n_vitimas se o total vem com
# n_vitimas conhecido; NA caso contrário. Nunca supõe uma vítima quando n_vitimas é desconhecido.
per_capita_value <- function(value, per_capita, n_vitimas) {
  n <- suppressWarnings(as.integer(n_vitimas))
  case_when(is.na(value) ~ NA_real_,
            per_capita %in% TRUE ~ value,
            !is.na(n) & n >= 1L ~ value / n,
            TRUE ~ NA_real_)
}

# --- 2. dataset analítico -------------------------------------------------------------------------------------------------
# events: saída de build_award_events() (opcionalmente apply_reviewed()); ipca: tibble(ref_month "YYYYMM", ipca_index).
# Acrescenta, para cada estágio e para valor_stj_efetivo: `<col>_real`, `<col>_real_pc` e `log_<col>_real` (log natural;
# NA para valor ≤ 0, que fica para a parte binária do modelo de duas partes, plano §3). Acrescenta `na_populacao`.
build_awards_dataset <- function(events, ipca, base_month = "202512", response = "valor_acordao_origem") {
  stopifnot(nrow(events) == 0 || !anyDuplicated(events[c("seq_documento", "event_k")]))
  aw <- add_real_values(events, ipca, base_month)
  defl <- attr(aw, "deflator")
  for (col in c(VALOR_COLS, "valor_stj_efetivo")) {
    real <- aw[[paste0(col, "_real")]]
    aw[[paste0(col, "_real_pc")]] <- per_capita_value(real, aw$per_capita, aw$n_vitimas)
    aw[[paste0("log_", col, "_real")]] <- ifelse(!is.na(real) & real > 0, log(real), NA_real_)
  }
  pop_ids <- analysis_population(events, response)$seq_documento
  aw$na_populacao <- aw$seq_documento %in% pop_ids
  aw <- relocate(aw, any_of(AWARDS_ID_COLS))
  attr(aw, "deflator") <- defl
  attr(aw, "response") <- response
  aw
}

# Meses de publicação sem índice do IPCA na série usada (o valor real sai NA nesses casos). Deve voltar vazio.
missing_ipca_months <- function(events, ipca, date_col = "data_publicacao") {
  m <- unique(format(as.Date(events[[date_col]]), "%Y%m")); m <- m[!is.na(m)]
  sort(setdiff(m, ipca$ref_month))
}

# --- 3. gravação --------------------------------------------------------------------------------------------------------
# Grava em Parquet pelo DuckDB (já usado pelo projeto; dispensa o pacote arrow). Datas viram DATE; lógicos, BOOLEAN.
write_awards_parquet <- function(awards, path) {
  if (!requireNamespace("duckdb", quietly = TRUE)) stop("pacote duckdb não instalado (renv::restore())")
  dir.create(dirname(path), showWarnings = FALSE, recursive = TRUE)
  con <- DBI::dbConnect(duckdb::duckdb()); on.exit(DBI::dbDisconnect(con, shutdown = TRUE), add = TRUE)
  duckdb::duckdb_register(con, "awards_df", as.data.frame(awards))
  DBI::dbExecute(con, sprintf("COPY (SELECT * FROM awards_df) TO '%s' (FORMAT PARQUET)", gsub("'", "''", normalizePath(path, mustWork = FALSE))))
  invisible(path)
}

# --- 4. data card ---------------------------------------------------------------------------------------------------------
# Somente contagens e metadados; nenhum texto de decisão, nome de parte ou relator. `meta` é uma lista com:
#   frozen (TRUE = v1 congelado após o G1), git_commit, generated (Date), db_note, inputs (tibble tabela/linhas),
#   ipca_file, ipca_sha256, parquet_path, parquet_sha256, n_revisados_fora.
awards_data_card <- function(awards, meta) {
  defl <- attr(awards, "deflator"); resp <- attr(awards, "response") %||% "valor_acordao_origem"
  status <- if (isTRUE(meta$frozen)) sprintf("**v%s congelado** (gate G3). Depois daqui, qualquer mudança de especificação vira linha no `decisions_log` (docs/10 §8).", AWARDS_SCHEMA_VERSION) else
    "**v0 — NÃO congelado (pré-G1).** Serve para conferir o código e as contagens; não alimenta estimação (docs/10 §0). Congelar só com `--freeze`, depois de o pesquisador declarar o G1."
  pop <- filter(awards, na_populacao)
  by_src <- count(awards, fonte_valores, name = "n")
  by_mat <- awards |> group_by(materia) |>
    summarise(n = n(), na_populacao = sum(na_populacao), alterou_stj = sum(alterou_stj %in% TRUE),
              origem_conhecida = sum(origem_conhecida %in% TRUE), .groups = "drop")
  stage_n <- tibble(coluna = c(VALOR_COLS, "valor_stj_efetivo"),
                    nominal = map_int(coluna, ~ sum(!is.na(awards[[.x]]))),
                    real = map_int(coluna, ~ sum(!is.na(awards[[paste0(.x, "_real")]]))),
                    real_pc = map_int(coluna, ~ sum(!is.na(awards[[paste0(.x, "_real_pc")]]))),
                    na_populacao = map_int(coluna, ~ sum(!is.na(pop[[paste0(.x, "_real")]]))))
  na_real <- sum(!is.na(awards[[resp]]) & is.na(awards[[paste0(resp, "_real")]]))
  c(sprintf("# 11 — Data card do dataset analítico (`awards.parquet`, esquema %s)", AWARDS_SCHEMA_VERSION), "",
    sprintf("Gerado por `scripts/11_build_awards.R` em %s (commit `%s`). %s", format(meta$generated %||% Sys.Date()), meta$git_commit %||% "desconhecido", status), "",
    "**Só contagens.** Nenhum texto de decisão, nome de parte, advogado ou magistrado sai deste arquivo nem do Parquet.", "",
    "## Origem dos dados", "", meta$db_note %||% "",
    if (!is.null(meta$inputs)) md_table(meta$inputs) else NULL, "",
    "## Arquivo", "",
    sprintf("- Parquet: `%s`", meta$parquet_path %||% "—"),
    sprintf("- SHA-256: `%s`", meta$parquet_sha256 %||% "—"),
    sprintf("- Linhas: %d (uma por evento decisório; `event_k = 1`) · colunas: %d", nrow(awards), ncol(awards)), "",
    "## Deflação (docs/10 §1 e §9, item 1)", "",
    sprintf("- IPCA (SIDRA 1737, variável 2266), mês-base **%s**; arquivo `%s` (SHA-256 `%s`).", defl$base_month %||% "—", meta$ipca_file %||% "—", meta$ipca_sha256 %||% "—"),
    sprintf("- Mês de referência: `%s` (publicação da decisão do STJ). **Limitação:** a data de fixação na origem não é extraída; a deflação fica subestimada em média.", defl$ref_date %||% "data_publicacao"),
    sprintf("- Valores de `%s` sem índice do IPCA para o mês: %d (deve ser 0).", resp, na_real), "",
    "## Atrito até a população de análise", "", md_table(attrition_table(awards, resp)), "",
    sprintf("População de análise (`na_populacao`): **%d** eventos = incluídos ∧ evento primário ∧ sem ambiguidade ∧ `%s` presente ∧ sem PJ autora.", nrow(pop), resp), "",
    "## Por matéria", "", md_table(by_mat), "",
    "## Valores disponíveis por estágio", "", md_table(stage_n), "",
    "`*_real_pc` só existe quando o texto fixa o valor por vítima ou `n_vitimas` é conhecido (docs/02 regra 3); `n_vitimas` vem apenas da revisão manual.", "",
    "## Fonte dos valores", "", md_table(by_src),
    if (!is.null(meta$n_revisados_fora)) sprintf("\nDocumentos revisados fora da seleção atual (não entram): %d.", meta$n_revisados_fora) else NULL, "",
    "## Limitações conhecidas", "",
    if (all(is.na(awards$autor_pj))) "- `autor_pj` ainda não é extraído nem anotado: a exclusão de pessoa jurídica autora (docs/10 §9, item 7) **não está aplicada**." else "- `autor_pj` preenchido: exclusão de PJ autora aplicada.",
    "- Origem conhecida só em parte dos documentos (docs/08); resultados de tribunal valem para \"documentos com origem identificável\" (docs/10 §4).",
    "- A validade da extração é medida no G1 (`docs/07_extraction_validity.md`); o extrator corrigido em 03/10 precisa de amostra nova antes do G1 (docs/RETOMAR_AQUI.md).",
    "", "## Dicionário", "", "Campos: `docs/data_dictionary.md` (seção Eventos decisórios e Dataset analítico).")
}
