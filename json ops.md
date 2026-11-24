Le problème vient de `->>` : il convertit la valeur JSON en `text`, et un JSON `null` **ou une clé absente** devient un SQL `NULL`. Si tu concatènes ensuite cette valeur pour construire le SQL de rollback, l’ensemble de l’expression peut devenir `NULL` — donc la requête générée disparaît.[1][2]

## Cause exacte

```sql
ctelog->>'log.oldcol1'
```

retourne :

- `NULL` si `oldcol1` est absent du JSONB ;
- `NULL` si `oldcol1` vaut JSON `null` ;
- le texte de la valeur sinon.

Or, dans une concaténation SQL :

```sql
'UPDATE ... SET col1 = ' || ctelog->>'log.oldcol1' || ...
```

si l’un des opérandes est `NULL`, le résultat complet est `NULL`. PostgreSQL ne génère donc aucune requête.[3][4]

## Solution : générer explicitement `NULL`

Ne passe pas par `->>` pour construire la valeur. Utilise `->`, qui conserve le JSON, puis produis soit un littéral SQL, soit le mot-clé `NULL` :

```sql
CASE
  WHEN ctelog->'log' ? 'oldcol1'
       AND jsonb_typeof(ctelog->'log'->'oldcol1') <> 'null'
  THEN (ctelog->'log'->'oldcol1')::text
  ELSE 'NULL'
END
```

Exemple de CTE de génération :

```sql
rollback_sql AS (
    SELECT
        nomtable,
        format(
            'UPDATE %I SET %I = %s WHERE %I = %s;',
            nomtable,
            colname,
            CASE
                WHEN log_value IS NULL OR jsonb_typeof(log_value) = 'null'
                THEN 'NULL'
                ELSE log_value::text
            END,
            id_column,
            id_value::text
        ) AS rollback_query
    FROM log_rows
)
```

Ici, `log_value` doit être extrait avec `->`, pas `->>` :

```sql
ctelog->'log'->'oldcol1'
```

Ainsi, une ancienne valeur `NULL` produira bien :

```sql
UPDATE client SET col1 = NULL WHERE idclient = 42;
```

et non une requête vide ou invalide.

## Version concrète

Supposons que ton CTE de log ressemble à ceci :

```sql
log_rows AS (
    SELECT
        'client'::text AS nomtable,
        updated.idclient AS idtable,
        updated.old_values AS log
    FROM updated
)
```

avec `log` de la forme :

```json
{
  "oldcol1": null,
  "oldcol2": "TOTO",
  "idtable": 42
}
```

Tu peux générer le rollback ainsi :

```sql
rollback_queries AS (
    SELECT
        nomtable,
        format(
            'UPDATE %I SET %I = %s WHERE idtable = %s;',
            nomtable,
            'col1',
            CASE
                WHEN log ? 'oldcol1'
                 AND jsonb_typeof(log->'oldcol1') <> 'null'
                THEN (log->'oldcol1')::text
                ELSE 'NULL'
            END,
            log->>'idtable'
        ) AS rollback_sql
    FROM log_rows
)
```

Résultat pour `oldcol1 = null` :

```sql
UPDATE client SET "col1" = NULL WHERE idtable = 42;
```

## Attention aux types

`->>` renvoie toujours du `text`. Si `oldcol1` était une date, un numérique ou un booléen, le rollback généré doit être correctement typé, sinon PostgreSQL peut rejeter la requête ou faire une conversion implicite indésirable.

Deux options robustes :

```sql
-- Valeur conservée comme JSON : recommandé
(log->'oldcol1')::text
```

ou, si tu veux forcer un type précis :

```sql
CASE
    WHEN log->'oldcol1' IS NULL
         OR jsonb_typeof(log->'oldcol1') = 'null'
    THEN 'NULL'
    ELSE format('%L', log->>'oldcol1')
END
```

Pour une colonne `date`, par exemple :

```sql
CASE
    WHEN log->'oldcol1' IS NULL
         OR jsonb_typeof(log->'oldcol1') = 'null'
    THEN 'NULL'
    ELSE format('%L::date', log->>'oldcol1')
END
```

## Recommandation production

- Stocke les anciennes valeurs dans le JSONB avec `->`, pas `->>`, afin de préserver le type JSON.
- Distingue explicitement « clé absente » et « valeur JSON null » seulement si cela a un sens métier ; sinon, traite les deux comme `NULL` SQL.
- Utilise `format()` avec `%I` pour les identifiants SQL et `%L`/`quote_nullable()` pour les valeurs textuelles. `%L` équivaut à `quote_nullable()` et produit bien `NULL` sans quotes pour une entrée SQL `NULL`.[3][5]
- Évite la concaténation directe `||` pour construire le SQL : c’est précisément ce qui rend toute la chaîne `NULL` dès qu’une ancienne valeur est `NULL`. [3][4]

Le correctif minimal est donc : remplacer

```sql
ctelog->>'log.oldcol1'
```

par une expression qui rend explicitement la chaîne `'NULL'` lorsque la valeur JSON est absente ou `null`.

Sources
[1] Documentation: 19: 9.17. JSON Functions and Operators https://www.postgresql.org/docs/current/functions-json.html
[2] Database Testing JSON Column Query Validation: A PostgreSQL Playbook https://qaskills.sh/blog/database-testing-json-column-query-validation
[3] Documentation: 18: 41.5. Basic Statements https://www.postgresql.org/docs/current/plpgsql-statements.html
[4] 43.5. Instructions de base https://docs.postgresql.fr/11/plpgsql-statements.html
[5] Documentation: 19: 9.4. String Functions and Operators https://www.postgresql.org/docs/current/functions-string.html
[6] postgresql - How to perform update operations on columns of type JSONB https://stackoverflow.com/questions/26703476/how-to-perform-update-operations-on-columns-of-type-jsonb
[7] quote_nullable() - pgPedia - a PostgreSQL Encyclopedia https://pgpedia.info/q/quote_nullable.html
[8] Documentation: 19: 9.8. Data Type Formatting Functions https://www.postgresql.org/docs/current/functions-formatting.html
[9] PostgreSQL QUOTE_NULLABLE Function https://www.pgtutorial.com/postgresql-string-functions/postgresql-quote_nullable/
[10] FORMAT — PostgreSQL Function Reference https://sql-academy.org/en/handbook/postgresql/format
[11] Documentation: 19: 8.14. JSON Types https://www.postgresql.org/docs/current/datatype-json.html
[12] Tables and Views — PostgREST 10.2 documentation https://docs.postgrest.org/en/v10/api.html
[13] PostgreSQL FORMAT: Formats Arguments based on a Format String https://neon.com/postgresql/string-functions/format
[14] Documentation: 9.0: Query Language (SQL) Functions https://www.postgresql.org/docs/9.0/xfunc-sql.html
[15] JSONB PostgreSQL: How To Store & Index JSON Data https://scalegrid.io/blog/using-jsonb-in-postgresql-how-to-effectively-store-index-json-data-in-postgresql/
