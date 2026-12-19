root <- Sys.getenv("STJMD_ROOT", unset = normalizePath(file.path(testthat::test_path(), "..", "..")))
for (f in c("validity_metrics", "annotation_vocab", "awards_rules", "awards_dataset")) source(file.path(root, "R", paste0(f, ".R")))

# IPCA sintético: índice 100 em jan/2024, +1 % ao mês até dez/2025 (mês-base)
ipca_syn <- tibble(ref_month = format(seq(as.Date("2024-01-01"), as.Date("2025-12-01"), by = "month"), "%Y%m"),
                   ipca_index = 100 * 1.01^(0:23))

cand <- function(doc, value, stage, category = "dano_moral", direction = "indeterminado", unit = "BRL", ...) {
  as_tibble(modifyList(list(seq_documento = doc, value = value, unit = unit, category = category, stage = stage, direction = direction,
                            in_precedent_quote = FALSE, reference_value = FALSE, extenso_mismatch = NA, per_capita = FALSE), list(...)))
}
docs_df <- function(ids, reg = paste0("R", ids), date = "2024-03-15") {
  tibble(seq_documento = ids, numero_registro = reg, classe = "AREsp", tipo_documento = "DECISAO",
         data_publicacao = as.Date(date), negativacao = TRUE, plano_saude = FALSE)
}
outc <- function(ids, outcome = "mantido_sumula7") tibble(seq_documento = ids, outcome = outcome, sumula7 = FALSE)

# três documentos: 1 incluído com origem 10.000; 2 sem valor de decisão; 3 = AgInt do mesmo processo de 1 (não primário)
events_syn <- function() {
  cands <- bind_rows(cand(1L, 10000, "origem_acordao"), cand(3L, 10000, "origem_acordao"), cand(2L, 999, "stj", in_precedent_quote = TRUE))
  docs <- bind_rows(docs_df(1:2), docs_df(3L, reg = "R1", date = "2024-06-10"))
  build_award_events(cands, outc(1:3), docs)
}

test_that("per_capita_value: per-victim value kept, total divided by known n_vitimas, unknown n stays NA", {
  expect_equal(per_capita_value(c(9000, 9000, 9000, NA), c(TRUE, FALSE, FALSE, FALSE), c(NA, 3L, NA, 2L)), c(9000, 3000, NA, NA))
  expect_true(is.na(per_capita_value(9000, FALSE, 0L)))   # n_vitimas = 0 não é divisor válido
})

test_that("build_awards_dataset deflates to the base month, adds per-capita and log columns and the population flag", {
  aw <- build_awards_dataset(events_syn(), ipca_syn, "202512")
  d1 <- filter(aw, seq_documento == 1)
  expect_equal(d1$valor_acordao_origem_real, 10000 * 1.01^(23 - 2), tolerance = 1e-9)   # mar/2024 → dez/2025
  expect_equal(d1$log_valor_acordao_origem_real, log(d1$valor_acordao_origem_real))
  expect_true(is.na(d1$valor_acordao_origem_real_pc))                                     # n_vitimas desconhecido
  expect_equal(aw$na_populacao, aw$seq_documento == 1)                                     # 2 excluído; 3 não é primário
  expect_equal(attr(aw, "deflator")$base_month, "202512")
  expect_equal(names(aw)[1:3], c("seq_documento", "event_k", "numero_registro"))
  expect_true(all(c("valor_stj_efetivo_real_pc", "log_valor_stj_real") %in% names(aw)))
})

test_that("per-capita columns use reviewed n_vitimas; zero values get NA log", {
  ev <- events_syn(); ev$n_vitimas[ev$seq_documento == 1] <- 2L
  ev$valor_sentenca[ev$seq_documento == 1] <- 0
  aw <- build_awards_dataset(ev, ipca_syn, "202512") |> filter(seq_documento == 1)
  expect_equal(aw$valor_acordao_origem_real_pc, aw$valor_acordao_origem_real / 2)
  expect_equal(aw$valor_sentenca_real, 0); expect_true(is.na(aw$log_valor_sentenca_real))
})

test_that("missing base month or publication month is caught", {
  expect_error(build_awards_dataset(events_syn(), filter(ipca_syn, ref_month != "202512"), "202512"), "mês-base 202512 ausente")
  expect_equal(missing_ipca_months(events_syn(), filter(ipca_syn, ref_month != "202406")), "202406")
  expect_length(missing_ipca_months(events_syn(), ipca_syn), 0)
})

test_that("duplicate (seq_documento, event_k) is refused", {
  ev <- events_syn(); expect_error(build_awards_dataset(bind_rows(ev, ev[1, ]), ipca_syn), "anyDuplicated")
})

test_that("data card has only counts, states v0 vs frozen and flags the missing PJ filter", {
  aw <- build_awards_dataset(events_syn(), ipca_syn, "202512")
  meta <- list(frozen = FALSE, git_commit = "abc1234", generated = as.Date("2026-12-19"), db_note = "Extração automática.",
               inputs = tibble(tabela = "stg.selected_docs", linhas = 3L), ipca_file = "data/raw/ipca/x.csv", ipca_sha256 = "f00",
               parquet_path = "data/interim/awards_v0.parquet", parquet_sha256 = "bar")
  card <- paste(awards_data_card(aw, meta), collapse = "\n")
  expect_match(card, "v0 — NÃO congelado", fixed = TRUE)
  expect_match(card, "População de análise (`na_populacao`): **1**", fixed = TRUE)
  expect_match(card, "**não está aplicada**", fixed = TRUE)
  expect_match(card, "mês-base **202512**", fixed = TRUE)
  expect_match(card, "sem índice do IPCA para o mês: 0", fixed = TRUE)
  expect_no_match(card, "R1")                                                  # nenhum identificador de processo vaza
  frozen <- paste(awards_data_card(aw, modifyList(meta, list(frozen = TRUE))), collapse = "\n")
  expect_match(frozen, "**v1.0 congelado**", fixed = TRUE)
})

test_that("write_awards_parquet round-trips through DuckDB", {
  skip_if_not_installed("duckdb")
  aw <- build_awards_dataset(events_syn(), ipca_syn, "202512")
  p <- file.path(tempdir(), "awards_test.parquet"); on.exit(unlink(p))
  write_awards_parquet(aw, p)
  con <- DBI::dbConnect(duckdb::duckdb()); on.exit(DBI::dbDisconnect(con, shutdown = TRUE), add = TRUE)
  back <- DBI::dbGetQuery(con, sprintf("SELECT * FROM read_parquet('%s') ORDER BY seq_documento", p))
  expect_equal(nrow(back), nrow(aw)); expect_equal(names(back), names(aw))
  expect_equal(back$valor_acordao_origem_real, arrange(aw, seq_documento)$valor_acordao_origem_real)
  expect_s3_class(back$data_publicacao, "Date")
})
