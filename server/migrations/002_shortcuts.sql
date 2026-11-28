CREATE TABLE shortcuts (
 device_id uuid NOT NULL REFERENCES devices,
 id text NOT NULL,
 label text NOT NULL,
 position int NOT NULL,
 PRIMARY KEY(device_id,id)
);
