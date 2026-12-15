CREATE TABLE contracts (
  id bigint PRIMARY KEY,
  status text NOT NULL,
  trial_ends timestamptz
);
