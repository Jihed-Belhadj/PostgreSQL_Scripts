WITH partitioned_tables AS (
    SELECT
        c.oid AS table_oid,
        n.nspname AS table_schema,
        c.relname AS table_name
    FROM pg_partitioned_table pt
    JOIN pg_class c ON c.oid = pt.partrelid
    JOIN pg_namespace n ON n.oid = c.relnamespace
),
partitions AS (
    SELECT
        inh.inhparent AS table_oid,
        count(*) AS partition_count
    FROM pg_inherits inh
    GROUP BY inh.inhparent
),
parent_indexes AS (
    SELECT
        ix.indrelid AS table_oid,
        count(*) AS parent_index_count,
        count(*) FILTER (WHERE NOT ix.indisvalid) AS invalid_parent_index_count
    FROM pg_index ix
    GROUP BY ix.indrelid
),
partition_indexes AS (
    SELECT

      inh.inhparent AS table_oid,
        count(*) AS partition_index_count,
        count(*) FILTER (WHERE NOT ix.indisvalid) AS invalid_partition_index_count
    FROM pg_inherits inh
    JOIN pg_index ix ON ix.indrelid = inh.inhrelid
    GROUP BY inh.inhparent
)
SELECT
    pt.table_schema,
    pt.table_name,
    COALESCE(p.partition_count, 0) AS partitions,
    COALESCE(pi.parent_index_count, 0) AS parent_indexes,
    COALESCE(pi.invalid_parent_index_count, 0) AS invalid_parent_indexes,
    COALESCE(pxi.partition_index_count, 0) AS partition_indexes,
    COALESCE(pxi.invalid_partition_index_count, 0) AS invalid_partition_indexes
FROM partitioned_tables pt
LEFT JOIN partitions p ON p.table_oid = pt.table_oid
LEFT JOIN parent_indexes pi ON pi.table_oid = pt.table_oid
LEFT JOIN partition_indexes pxi ON pxi.table_oid = pt.table_oid
ORDER BY
    invalid_parent_indexes DESC,
    invalid_partition_indexes DESC,
    pt.table_schema,
    pt.table_name;

-- invalid index 

SELECT
    tn.nspname AS table_schema,
    t.relname AS table_name,
    in_n.nspname AS index_schema,
    i.relname AS index_name,
    ix.indisprimary,
    ix.indisunique,
    ix.indisvalid,
    ix.indisready,
    pg_get_indexdef(i.oid) AS index_definition
FROM pg_index ix
JOIN pg_class t ON t.oid = ix.indrelid
JOIN pg_namespace tn ON tn.oid = t.relnamespace
JOIN pg_class i ON i.oid = ix.indexrelid
JOIN pg_namespace in_n ON in_n.oid = i.relnamespace
WHERE NOT ix.indisvalid
ORDER BY tn.nspname, t.relname, i.relname;

-- list index fils/father

SELECT
    parent_n.nspname AS parent_schema,
    parent_i.relname AS parent_index,
    child_n.nspname AS child_schema,
    child_i.relname AS child_index,
    child_ix.indisvalid AS child_index_valid,
    parent_ix.indisvalid AS parent_index_valid
FROM pg_index parent_ix
JOIN pg_class parent_i ON parent_i.oid = parent_ix.indexrelid
JOIN pg_namespace parent_n ON parent_n.oid = parent_i.relnamespace
JOIN pg_class parent_t ON parent_t.oid = parent_ix.indrelid
JOIN pg_inherits inh ON inh.inhparent = parent_t.oid
JOIN pg_class child_t ON child_t.oid = inh.inhrelid
JOIN pg_namespace child_n ON child_n.oid = child_t.relnamespace
JOIN pg_index child_ix ON child_ix.indrelid = child_t.oid
JOIN pg_class child_i ON child_i.oid = child_ix.indexrelid
JOIN pg_namespace child_in ON child_in.oid = child_i.relnamespace
WHERE parent_ix.indisprimary
ORDER BY
    parent_n.nspname,
    parent_i.relname,
    child_t.relname;

-- index attachement

SELECT
    parent_n.nspname AS parent_schema,
    parent_i.relname AS parent_index,
    child_n.nspname AS partition_schema,
    child_t.relname AS partition_table,
    child_i.relname AS partition_index,
    parent_ix.indisvalid AS parent_index_valid,
    child_ix.indisvalid AS partition_index_valid,
    pg_get_indexdef(child_i.oid) AS partition_index_definition
FROM pg_index parent_ix
JOIN pg_class parent_i ON parent_i.oid = parent_ix.indexrelid
JOIN pg_namespace parent_n ON parent_n.oid = parent_i.relnamespace
JOIN pg_class parent_t ON parent_t.oid = parent_ix.indrelid
JOIN pg_inherits inh ON inh.inhparent = parent_t.oid
JOIN pg_class child_t ON child_t.oid = inh.inhrelid
JOIN pg_namespace child_n ON child_n.oid = child_t.relnamespace
LEFT JOIN pg_index child_ix
    ON child_ix.indrelid = child_t.oid
   AND child_ix.indpred IS NOT DISTINCT FROM parent_ix.indpred
   AND child_ix.indclass = parent_ix.indclass
   AND child_ix.indcollation = parent_ix.indcollation
   AND child_ix.indkey = parent_ix.indkey
   AND child_ix.indoption = parent_ix.indoption
   AND child_ix.indisunique = parent_ix.indisunique
   AND child_ix.indisprimary = parent_ix.indisprimary
LEFT JOIN pg_class child_i ON child_i.oid = child_ix.indexrelid
LEFT JOIN pg_namespace child_in ON child_in.oid = child_i.relnamespace
ORDER BY
    parent_n.nspname,
    parent_i.relname,
    child_t.relname;

-- partionned table and their partitions
SELECT
    parent_n.nspname AS parent_schema,
    parent_c.relname AS parent_table,
    child_n.nspname AS partition_schema,
    child_c.relname AS partition_name,
    pg_get_expr(child_c.relpartbound, child_c.oid) AS partition_bound
FROM pg_inherits inh
JOIN pg_class parent_c ON parent_c.oid = inh.inhparent
JOIN pg_namespace parent_n ON parent_n.oid = parent_c.relnamespace
JOIN pg_class child_c ON child_c.oid = inh.inhrelid
JOIN pg_namespace child_n ON child_n.oid = child_c.relnamespace
ORDER BY
    parent_n.nspname,
    parent_c.relname,
    child_c.relname;

-- partitionned table indexes

SELECT
    tn.nspname AS table_schema,
    t.relname AS table_name,
    in_n.nspname AS index_schema,
    i.relname AS index_name,
    ix.indisunique AS is_unique,
    ix.indisprimary AS is_primary,
    ix.indisvalid AS is_valid,
    ix.indisready AS is_ready,
    pg_get_indexdef(i.oid) AS index_definition
FROM pg_index ix
JOIN pg_class t ON t.oid = ix.indrelid
JOIN pg_namespace tn ON tn.oid = t.relnamespace
JOIN pg_class i ON i.oid = ix.indexrelid
JOIN pg_namespace in_n ON in_n.oid = i.relnamespace
JOIN pg_partitioned_table pt ON pt.partrelid = t.oid
ORDER BY
    tn.nspname,
    t.relname,
    in_n.nspname,
    i.relname;

