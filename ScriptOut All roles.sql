SELECT 'CREATE ROLE ' || rolname || ' ' ||
       'WITH ' || ' ' ||
       CASE WHEN rolsuper THEN 'SUPERUSER' ELSE 'NOSUPERUSER' END || ' ' ||
       CASE WHEN rolinherit THEN 'INHERIT' ELSE 'NOINHERIT' END || ' ' ||
       CASE WHEN rolcreaterole THEN 'CREATEROLE' ELSE 'NOCREATEROLE' END || ' ' ||
       CASE WHEN rolcreatedb THEN 'CREATEDB' ELSE 'NOCREATEDB' END || ' ' ||
       CASE WHEN rolcanlogin THEN 'LOGIN' ELSE 'NOLOGIN' END || ' ' ||
       CASE WHEN rolreplication THEN 'REPLICATION' ELSE 'NOREPLICATION' END || ' ' ||
       CASE WHEN rolcanlogin THEN 'ENCRYPTED PASSWORD ''' || passwd || '''' ELSE '' END || ' ' || ';' AS role_sql
FROM pg_roles
LEFT OUTER JOIN pg_shadow
ON pg_roles.oid=pg_shadow.usesysid
WHERE rolname !~ '^pg_' AND rolname <> 'postgres'; -- Exclure les rôles système
