# Curso Inteligencia Sanitaria, S5. Funciones para el ejercicio retrospectivo.
# Entrada: casos semanales consolidados. No descarga datos ni escribe archivos.
# El modelo, los intervalos y los umbrales son docentes, no un sistema validado.

preparar_serie_s5 <- function(dengue, inicio = 2014L, fin = 2024L) {
  stopifnot(inicio <= fin, !anyNA(dengue[c("ano", "semana", "casos")]),
            all(dengue$casos >= 0), all(dengue$casos == floor(dengue$casos)))
  # El calendario epidemiológico comienza el domingo (epiweek/epiyear).
  dias <- seq(as.Date(paste0(inicio - 1L, "-12-20")),
              as.Date(paste0(fin + 1L, "-01-10")), by = "day")
  domingos <- dias[lubridate::wday(dias) == 1L]
  calendario <- tibble::tibble(fecha = domingos,
                              ano = lubridate::epiyear(domingos),
                              semana = lubridate::epiweek(domingos)) |>
    dplyr::filter(ano >= inicio, ano <= fin)
  conteos <- dengue |>
    dplyr::filter(ano >= inicio, ano <= fin) |>
    dplyr::group_by(ano, semana) |>
    dplyr::summarise(casos = sum(casos), .groups = "drop")
  stopifnot(nrow(dplyr::anti_join(conteos, calendario,
                                by = c("ano", "semana"))) == 0L)
  calendario |>
    dplyr::left_join(conteos, by = c("ano", "semana"),
                     relationship = "one-to-one") |>
    # Supuesto del ejercicio: extracto completo de notificaciones consolidadas
    # del ámbito y periodo, con combinaciones sin casos omitidas.
    dplyr::mutate(casos = tidyr::replace_na(casos, 0)) |>
    dplyr::arrange(fecha)
}

pronosticar_s5 <- function(historia, h = 4L, S = 4000L,
                           umbral = 250, semilla = 20261207L) {
  stopifnot(nrow(historia) >= 104L, h >= 1L, h <= 4L, S >= 100L,
            !anyNA(historia[c("fecha", "semana", "casos")]),
            all(diff(as.numeric(historia$fecha)) == 7),
            all(historia$casos >= 0), all(historia$casos == floor(historia$casos)))
  entrenar <- historia |>
    dplyr::mutate(previo = dplyr::lag(casos),
                  seno = sin(2 * pi * semana / 52.18),
                  coseno = cos(2 * pi * semana / 52.18)) |>
    dplyr::filter(!is.na(previo))
  # Un modelo de conteos con estacionalidad y dependencia de la semana previa.
  modelo <- MASS::glm.nb(casos ~ log1p(previo) + seno + coseno,
                         data = entrenar, control = stats::glm.control(maxit = 100))
  stopifnot(isTRUE(modelo$converged), is.finite(modelo$theta), modelo$theta > 0,
            all(is.finite(stats::coef(modelo))))
  fechas <- max(historia$fecha) + 7L * seq_len(h)
  futuro <- tibble::tibble(horizonte = seq_len(h), fecha = fechas,
                           ano = lubridate::epiyear(fechas),
                           semana = lubridate::epiweek(fechas))
  set.seed(semilla)
  caminos <- matrix(NA_real_, nrow = S, ncol = h)
  previo <- rep(tail(historia$casos, 1), S)
  for (k in seq_len(h)) {
    entrada <- data.frame(previo = previo,
                          seno = sin(2 * pi * futuro$semana[k] / 52.18),
                          coseno = cos(2 * pi * futuro$semana[k] / 52.18))
    mu <- stats::predict(modelo, newdata = entrada, type = "response")
    stopifnot(all(is.finite(mu)), all(mu > 0))
    caminos[, k] <- stats::rnbinom(S, mu = mu, size = modelo$theta)
    previo <- caminos[, k] # En h > 1 usamos el camino simulado, no casos futuros.
  }
  q <- function(p) apply(caminos, 2, stats::quantile, probs = p, type = 1)
  resumen <- futuro |>
    dplyr::mutate(naive = tail(historia$casos, 1),
                  mediana = q(0.5), inferior80 = q(0.1), superior80 = q(0.9),
                  inferior95 = q(0.025), superior95 = q(0.975),
                  prob_superar = colMeans(caminos > umbral))
  list(resumen = resumen, caminos = caminos, modelo = modelo,
       origen = max(historia$fecha), umbral = umbral)
}

evaluar_s5 <- function(serie, ano_evaluacion = 2023L, S = 2000L) {
  # Trece orígenes, separados cuatro semanas: cada uno evalúa h = 1,...,4.
  objetivos <- serie |>
    dplyr::filter(ano == ano_evaluacion, semana %in% seq(1L, 49L, by = 4L))
  dplyr::bind_rows(lapply(seq_len(nrow(objetivos)), function(i) {
    fecha_origen <- objetivos$fecha[i] - 7L
    historia <- serie |> dplyr::filter(fecha <= fecha_origen)
    salida <- pronosticar_s5(historia, S = S, semilla = 20261207L + i)
    salida$resumen |>
      dplyr::mutate(origen = fecha_origen) |>
      dplyr::left_join(dplyr::select(serie, fecha, observado = casos),
                       by = "fecha", relationship = "many-to-one")
  })) |>
    dplyr::mutate(error_nb = abs(observado - mediana),
                  error_naive = abs(observado - naive),
                  cubre80 = observado >= inferior80 & observado <= superior80,
                  ancho80 = superior80 - inferior80,
                  score80 = ancho80 + 10 * pmax(inferior80 - observado, 0) +
                    10 * pmax(observado - superior80, 0))
}

resumir_evaluacion_s5 <- function(evaluacion) {
  stopifnot(!anyNA(evaluacion[c("observado", "mediana", "naive")]))
  evaluacion |>
    dplyr::group_by(horizonte) |>
    dplyr::summarise(n = dplyr::n(), MAE_naive = mean(error_naive),
                     MAE_nb = mean(error_nb), cobertura80 = mean(cubre80),
                     ancho80 = mean(ancho80), IS80 = mean(score80), .groups = "drop")
}
