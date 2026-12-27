INSERT INTO items(name) SELECT 'seed ' || g FROM generate_series(1,1000) g;
