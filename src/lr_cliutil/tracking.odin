package lr_cliutil

import "core:fmt"
import "core:mem"

TRACK_MEMORY :: #config(TRACK_MEMORY, false)

init_tracking_allocator :: proc(
	track: ^mem.Tracking_Allocator,
) -> mem.Allocator {
	mem.tracking_allocator_init(track, context.allocator)
	return mem.tracking_allocator(track)
}

report_and_destroy_tracking_allocator :: proc(track: ^mem.Tracking_Allocator) {
	if len(track.allocation_map) > 0 {
		fmt.eprintf(
			"\n=== %v allocations not freed: ===\n",
			len(track.allocation_map),
		)
		for _, entry in track.allocation_map {
			fmt.eprintf("- %v bytes @ %v\n", entry.size, entry.location)
		}
	}
	if len(track.bad_free_array) > 0 {
		fmt.eprintf(
			"\n=== %v incorrect frees: ===\n",
			len(track.bad_free_array),
		)
		for entry in track.bad_free_array {
			fmt.eprintf("- %p @ %v\n", entry.memory, entry.location)
		}
	}
	mem.tracking_allocator_destroy(track)
}
