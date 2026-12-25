-- Settings admins edit from the admin app. The YAML files hold the
-- defaults: file_value is the file's text the row last saw. At start, a
-- row nobody changed (value = file_value) follows the file; a row an admin
-- changed keeps the admin's value.

-- One section of settings (e.g. wallet, rooms, terms), as YAML text.
CREATE TABLE IF NOT EXISTS settings (
    key        text PRIMARY KEY,
    value      text NOT NULL,
    file_value text NOT NULL,
    updated_at timestamptz NOT NULL DEFAULT now(),
    updated_by uuid REFERENCES users(id) ON DELETE SET NULL
);

-- The app's UI strings, one row per language and key. An empty value
-- falls back to the default language.
CREATE TABLE IF NOT EXISTS ui_strings (
    lang       text NOT NULL,
    key        text NOT NULL,
    value      text NOT NULL,
    file_value text NOT NULL DEFAULT '',
    updated_at timestamptz NOT NULL DEFAULT now(),
    updated_by uuid REFERENCES users(id) ON DELETE SET NULL,
    PRIMARY KEY (lang, key)
);
