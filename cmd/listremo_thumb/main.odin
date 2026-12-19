package main

import "core:mem"
import "core:os"
import "../../src/lr_cliutil"
import "../../src/lr_thumb_cli"

main :: proc() {
	when lr_cliutil.TRACK_MEMORY {
		track: mem.Tracking_Allocator
		context.allocator = lr_cliutil.init_tracking_allocator(&track)
	}

	code := lr_thumb_cli.run_thumb_app(os.args)
	free_all(context.temp_allocator)

	when lr_cliutil.TRACK_MEMORY {
		lr_cliutil.report_and_destroy_tracking_allocator(&track)
	}
	os.exit(code)
}
