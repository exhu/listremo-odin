package lr_thumb_cli

import "../lr_cliutil"

Thumb_Cli_Context :: struct {
	db_ctx:          lr_cliutil.Db_Context,
	catalog_db_path: string,
	data_dir:        string,
	busy_timeout_ms: u32,
}
