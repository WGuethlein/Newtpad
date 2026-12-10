```sql
-- active users by month
SELECT u.id, COUNT(*) AS total, MAX(o.amount) / 2.5
FROM users u
LEFT JOIN orders o ON o.user_id = u.id
WHERE u.active = TRUE AND u.name LIKE 'A%' AND o.note IS NOT NULL
GROUP BY u.id
HAVING COUNT(*) >= 10;
/* insert one */
INSERT INTO users (name, email) VALUES ('O''Brien', "x@y.z");
```
