CREATE OR REPLACE PROCEDURE dupliquer_planche_tarif(
    p_mtc_id     INT,
    p_borne_inf  SMALLINT,
    p_borne_sup  SMALLINT DEFAULT NULL
)
LANGUAGE plpgsql
AS $$
DECLARE
    v_tbl_source_id  INT;
    v_nb_copies      INT;
    v_existe_sup     BOOLEAN;
    v_next_order     INT;
    v_new_tbl_id     INT;
BEGIN
    -- Verrou transactionnel par matrice pour éviter les collisions sur tbl_number_order
    PERFORM pg_advisory_xact_lock(p_mtc_id);

    -- 1. Vérifier l'existence de la planche de référence (borne inf)
    SELECT tbl_id
    INTO v_tbl_source_id
    FROM tarif_table
    WHERE mtc_id = p_mtc_id
      AND tbl_number_order = p_borne_inf;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Planche (tbl_number_order = %) introuvable pour la matrice %.',
            p_borne_inf, p_mtc_id;
    END IF;

    -- 2. Vérifier la borne sup (optionnelle) et calculer le nombre de duplications
    IF p_borne_sup IS NULL THEN
        v_nb_copies := 1;
    ELSE
        IF p_borne_sup <= p_borne_inf THEN
            RAISE EXCEPTION 'La borne supérieure (%) doit être strictement supérieure à la borne inférieure (%).',
                p_borne_sup, p_borne_inf;
        END IF;

        SELECT EXISTS (
            SELECT 1
            FROM tarif_table
            WHERE mtc_id = p_mtc_id
              AND tbl_number_order = p_borne_sup
        )
        INTO v_existe_sup;

        IF NOT v_existe_sup THEN
            RAISE EXCEPTION 'Planche supérieure (tbl_number_order = %) introuvable pour la matrice %.',
                p_borne_sup, p_mtc_id;
        END IF;

        v_nb_copies := p_borne_sup::INT - p_borne_inf::INT;
    END IF;

    -- 3. Duplication autant de fois que demandé
    FOR i IN 1..v_nb_copies LOOP
        SELECT COALESCE(MAX(tbl_number_order), 0)::INT + 1
        INTO v_next_order
        FROM tarif_table
        WHERE mtc_id = p_mtc_id;

        IF v_next_order > 32767 THEN
            RAISE EXCEPTION 'Dépassement de la capacité smallint pour tbl_number_order sur la matrice %.',
                p_mtc_id;
        END IF;

        -- 3a. tarif_table
        INSERT INTO tarif_table (
            mtc_id,
            sts_id,
            tbl_number_order,
            tbl_title,
            tbl_creation_date,
            tbl_update_date
        )
        SELECT
            mtc_id,
            sts_id,
            v_next_order::SMALLINT,
            LEFT(tbl_title || ' (copie ' || i || ')', 100),
            now(),
            now()
        FROM tarif_table
        WHERE tbl_id = v_tbl_source_id
        RETURNING tbl_id INTO v_new_tbl_id;

        -- 3b. joint_tarif_table_condition
        INSERT INTO joint_tarif_table_condition (tbl_id, cdt_id)
        SELECT v_new_tbl_id, cdt_id
        FROM joint_tarif_table_condition
        WHERE tbl_id = v_tbl_source_id;

        -- Tables temporaires de correspondance pour cette copie
        CREATE TEMP TABLE tmp_map_line (
            old_ln_id INT PRIMARY KEY,
            new_ln_id INT NOT NULL
        ) ON COMMIT DROP;

        CREATE TEMP TABLE tmp_map_col (
            old_col_id INT PRIMARY KEY,
            new_col_id INT NOT NULL
        ) ON COMMIT DROP;

        CREATE TEMP TABLE tmp_map_prime (
            old_prm_id INT PRIMARY KEY,
            new_prm_id INT NOT NULL
        ) ON COMMIT DROP;

        -- 3c. tarif_line + correspondance ln_id
        WITH ins_line AS (
            INSERT INTO tarif_line (
                tbl_id,
                sts_id,
                ln_order,
                ln_title,
                ln_creation_date,
                ln_update_date
            )
            SELECT
                v_new_tbl_id,
                sts_id,
                ln_order,
                ln_title,
                now(),
                now()
            FROM tarif_line
            WHERE tbl_id = v_tbl_source_id
            RETURNING ln_id AS new_ln_id, ln_order, ln_title
        ),
        src_line AS (
            SELECT
                ln_id AS old_ln_id,
                ln_order,
                ln_title,
                ROW_NUMBER() OVER (PARTITION BY ln_order, ln_title ORDER BY ln_id) AS rn
            FROM tarif_line
            WHERE tbl_id = v_tbl_source_id
        ),
        dst_line AS (
            SELECT
                new_ln_id,
                ln_order,
                ln_title,
                ROW_NUMBER() OVER (PARTITION BY ln_order, ln_title ORDER BY new_ln_id) AS rn
            FROM ins_line
        )
        INSERT INTO tmp_map_line (old_ln_id, new_ln_id)
        SELECT s.old_ln_id, d.new_ln_id
        FROM src_line s
        JOIN dst_line d
          ON d.ln_order = s.ln_order
         AND d.ln_title IS NOT DISTINCT FROM s.ln_title
         AND d.rn = s.rn;

        -- 3d. joint_tarif_line_condition
        INSERT INTO joint_tarif_line_condition (ln_id, cdt_id)
        SELECT m.new_ln_id, j.cdt_id
        FROM joint_tarif_line_condition j
        JOIN tmp_map_line m ON m.old_ln_id = j.ln_id;

        -- 3e. tarif_column + correspondance col_id
        WITH ins_col AS (
            INSERT INTO tarif_column (
                tbl_id,
                sts_id,
                col_order,
                col_title,
                col_creation_date,
                col_update_date
            )
            SELECT
                v_new_tbl_id,
                sts_id,
                col_order,
                col_title,
                now(),
                now()
            FROM tarif_column
            WHERE tbl_id = v_tbl_source_id
            RETURNING col_id AS new_col_id, col_order, col_title
        ),
        src_col AS (
            SELECT
                col_id AS old_col_id,
                col_order,
                col_title,
                ROW_NUMBER() OVER (PARTITION BY col_order, col_title ORDER BY col_id) AS rn
            FROM tarif_column
            WHERE tbl_id = v_tbl_source_id
        ),
        dst_col AS (
            SELECT
                new_col_id,
                col_order,
                col_title,
                ROW_NUMBER() OVER (PARTITION BY col_order, col_title ORDER BY new_col_id) AS rn
            FROM ins_col
        )
        INSERT INTO tmp_map_col (old_col_id, new_col_id)
        SELECT s.old_col_id, d.new_col_id
        FROM src_col s
        JOIN dst_col d
          ON d.col_order = s.col_order
         AND d.col_title IS NOT DISTINCT FROM s.col_title
         AND d.rn = s.rn;

        -- 3f. joint_tarif_column_condition
        INSERT INTO joint_tarif_column_condition (col_id, cdt_id)
        SELECT m.new_col_id, j.cdt_id
        FROM joint_tarif_column_condition j
        JOIN tmp_map_col m ON m.old_col_id = j.col_id;

        -- 3g. tarif_prime + correspondance prm_id
        WITH src_prime AS (
            SELECT
                p.prm_id,
                p.pd_id,
                mc.new_col_id,
                ml.new_ln_id,
                p.sts_id,
                ROW_NUMBER() OVER (
                    PARTITION BY p.pd_id, mc.new_col_id, ml.new_ln_id, p.sts_id
                    ORDER BY p.prm_id
                ) AS rn
            FROM tarif_prime p
            LEFT JOIN tmp_map_col  mc ON mc.old_col_id = p.col_id
            LEFT JOIN tmp_map_line ml ON ml.old_ln_id  = p.ln_id
            WHERE (p.ln_id IN (SELECT old_ln_id FROM tmp_map_line))
               OR (p.col_id IN (SELECT old_col_id FROM tmp_map_col))
        ),
        ins_prime AS (
            INSERT INTO tarif_prime (
                pd_id,
                col_id,
                ln_id,
                sts_id,
                prm_creation_date,
                prm_update_date
            )
            SELECT
                pd_id,
                new_col_id,
                new_ln_id,
                sts_id,
                now(),
                now()
            FROM src_prime
            RETURNING prm_id AS new_prm_id, pd_id, col_id, ln_id, sts_id
        ),
        dst_prime AS (
            SELECT
                new_prm_id,
                pd_id,
                col_id,
                ln_id,
                sts_id,
                ROW_NUMBER() OVER (
                    PARTITION BY pd_id, col_id, ln_id, sts_id
                    ORDER BY new_prm_id
                ) AS rn
            FROM ins_prime
        )
        INSERT INTO tmp_map_prime (old_prm_id, new_prm_id)
        SELECT s.prm_id, d.new_prm_id
        FROM src_prime s
        JOIN dst_prime d
          ON d.pd_id IS NOT DISTINCT FROM s.pd_id
         AND d.col_id IS NOT DISTINCT FROM s.new_col_id
         AND d.ln_id IS NOT DISTINCT FROM s.new_ln_id
         AND d.sts_id IS NOT DISTINCT FROM s.sts_id
         AND d.rn = s.rn;

        -- 3h. tarif_prime_detail
        INSERT INTO tarif_prime_detail (
            prm_id,
            cpt_prm_id,
            sts_id,
            prm_dtl_value,
            prm_dtl_creation_date,
            prm_dtl_update_date
        )
        SELECT
            mp.new_prm_id,
            d.cpt_prm_id,
            d.sts_id,
            d.prm_dtl_value,
            now(),
            now()
        FROM tarif_prime_detail d
        JOIN tmp_map_prime mp ON mp.old_prm_id = d.prm_id;

        -- Nettoyage des tables temp à la fin de chaque itération de boucle
        DROP TABLE tmp_map_prime;
        DROP TABLE tmp_map_col;
        DROP TABLE tmp_map_line;
    END LOOP;
END;
$$;
