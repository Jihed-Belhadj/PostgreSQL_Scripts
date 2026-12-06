CREATE OR REPLACE PROCEDURE sp_dupliquer_planches(
    p_mtc_id    integer,
    p_borne_inf integer,
    p_borne_sup integer DEFAULT NULL
)
LANGUAGE plpgsql
AS $$
DECLARE
    v_src_id     integer;
    v_prev_order smallint;
    v_new_tbl    integer;
    v_k          integer;
    v_created    integer := 0;
    v_seq_ln     text := pg_get_serial_sequence('tarif_line',   'ln_id');
    v_seq_col    text := pg_get_serial_sequence('tarif_column', 'col_id');
    v_seq_prm    text := pg_get_serial_sequence('tarif_prime',  'prm_id');
BEGIN
    -- Sérialise les duplications sur une même matrice (libéré en fin de transaction)
    PERFORM pg_advisory_xact_lock(hashtext('dup_planche_' || p_mtc_id));

    -- Validation des paramètres
    IF p_borne_inf IS NULL THEN
        RAISE EXCEPTION 'La borne inf est obligatoire';
    END IF;
    IF p_borne_sup IS NOT NULL AND p_borne_sup <= p_borne_inf THEN
        RAISE EXCEPTION 'La borne sup (%) doit être > borne inf (%)', p_borne_sup, p_borne_inf;
    END IF;

    -- Instantané des planches d'origine avec leur numéro déduit de tbl_title
    DROP TABLE IF EXISTS tmp_planche;
    CREATE TEMP TABLE tmp_planche ON COMMIT DROP AS
    SELECT tbl_id, tbl_number_order, tbl_title,
           (substring(tbl_title FROM '\d+'))::integer AS num
    FROM tarif_table
    WHERE mtc_id = p_mtc_id
      AND tbl_title ~ '\d+';

    -- Existence borne inf
    IF NOT EXISTS (SELECT 1 FROM tmp_planche WHERE num = p_borne_inf) THEN
        RAISE EXCEPTION 'Borne inf % introuvable pour la matrice %', p_borne_inf, p_mtc_id;
    END IF;

    -- Existence borne sup
    IF p_borne_sup IS NOT NULL
       AND NOT EXISTS (SELECT 1 FROM tmp_planche WHERE num = p_borne_sup) THEN
        RAISE EXCEPTION 'Borne sup % introuvable pour la matrice %', p_borne_sup, p_mtc_id;
    END IF;

    -- Tables de mapping ancien id -> nouvel id
    DROP TABLE IF EXISTS tmp_map_ln;
    DROP TABLE IF EXISTS tmp_map_col;
    DROP TABLE IF EXISTS tmp_map_prm;
    CREATE TEMP TABLE tmp_map_ln  (old_id int, new_id int) ON COMMIT DROP;
    CREATE TEMP TABLE tmp_map_col (old_id int, new_id int) ON COMMIT DROP;
    CREATE TEMP TABLE tmp_map_prm (old_id int, new_id int) ON COMMIT DROP;

    FOR v_k IN p_borne_inf + 1 .. COALESCE(p_borne_sup - 1, p_borne_inf + 1) LOOP

        -- Numéro déjà présent : on saute
        CONTINUE WHEN EXISTS (SELECT 1 FROM tmp_planche WHERE num = v_k);

        -- Source du contenu : planche d'origine la plus proche en dessous
        SELECT tbl_id INTO v_src_id
        FROM tmp_planche
        WHERE num < v_k
        ORDER BY num DESC
        LIMIT 1;

        -- Rang de la planche de numéro immédiatement inférieur (existante ou déjà créée)
        SELECT tbl_number_order INTO v_prev_order
        FROM tarif_table
        WHERE mtc_id = p_mtc_id
          AND tbl_title ~ '\d+'
          AND (substring(tbl_title FROM '\d+'))::integer < v_k
        ORDER BY (substring(tbl_title FROM '\d+'))::integer DESC
        LIMIT 1;

        -- Décalage des rangs suivants
        UPDATE tarif_table
           SET tbl_number_order = tbl_number_order + 1,
               tbl_update_date  = now()
         WHERE mtc_id = p_mtc_id
           AND tbl_number_order > v_prev_order;

        TRUNCATE tmp_map_ln, tmp_map_col, tmp_map_prm;
        v_created := v_created + 1;

        -- 1. Planche
        INSERT INTO tarif_table (mtc_id, sts_id, tbl_number_order, tbl_title)
        SELECT mtc_id, sts_id, v_prev_order + 1,
               regexp_replace(tbl_title, '\d+', v_k::text)   -- 1re suite de chiffres uniquement
        FROM tarif_table
        WHERE tbl_id = v_src_id
        RETURNING tbl_id INTO v_new_tbl;

        INSERT INTO joint_tarif_table_condition (tbl_id, cdt_id)
        SELECT v_new_tbl, cdt_id
        FROM joint_tarif_table_condition
        WHERE tbl_id = v_src_id;

        -- 2. Lignes
        INSERT INTO tmp_map_ln
        SELECT ln_id, nextval(v_seq_ln)
        FROM tarif_line
        WHERE tbl_id = v_src_id;

        INSERT INTO tarif_line (ln_id, tbl_id, sts_id, ln_order, ln_title)
        SELECT m.new_id, v_new_tbl, l.sts_id, l.ln_order, l.ln_title
        FROM tarif_line l
        JOIN tmp_map_ln m ON m.old_id = l.ln_id;

        INSERT INTO joint_tarif_line_condition (ln_id, cdt_id)
        SELECT m.new_id, j.cdt_id
        FROM joint_tarif_line_condition j
        JOIN tmp_map_ln m ON m.old_id = j.ln_id;

        -- 3. Colonnes
        INSERT INTO tmp_map_col
        SELECT col_id, nextval(v_seq_col)
        FROM tarif_column
        WHERE tbl_id = v_src_id;

        INSERT INTO tarif_column (col_id, tbl_id, sts_id, col_order, col_title)
        SELECT m.new_id, v_new_tbl, c.sts_id, c.col_order, c.col_title
        FROM tarif_column c
        JOIN tmp_map_col m ON m.old_id = c.col_id;

        INSERT INTO joint_tarif_column_condition (col_id, cdt_id)
        SELECT m.new_id, j.cdt_id
        FROM joint_tarif_column_condition j
        JOIN tmp_map_col m ON m.old_id = j.col_id;

        -- 4. Primes
        INSERT INTO tmp_map_prm
        SELECT p.prm_id, nextval(v_seq_prm)
        FROM tarif_prime p
        WHERE p.ln_id  IN (SELECT old_id FROM tmp_map_ln)
           OR p.col_id IN (SELECT old_id FROM tmp_map_col);

        INSERT INTO tarif_prime (prm_id, pd_id, col_id, ln_id, sts_id)
        SELECT m.new_id, p.pd_id, mc.new_id, ml.new_id, p.sts_id
        FROM tarif_prime p
        JOIN tmp_map_prm m       ON m.old_id  = p.prm_id
        LEFT JOIN tmp_map_col mc ON mc.old_id = p.col_id
        LEFT JOIN tmp_map_ln  ml ON ml.old_id = p.ln_id;

        -- 5. Détails des primes
        INSERT INTO tarif_prime_detail (prm_id, cpt_prm_id, sts_id, prm_dtl_value)
        SELECT m.new_id, d.cpt_prm_id, d.sts_id, d.prm_dtl_value
        FROM tarif_prime_detail d
        JOIN tmp_map_prm m ON m.old_id = d.prm_id;

    END LOOP;

    RAISE NOTICE '% planche(s) créée(s) pour la matrice %', v_created, p_mtc_id;
END;
$$;
