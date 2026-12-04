package main

import "core:fmt"
import "core:strings"
import "core:time"

write_datetime_sb :: proc(sb: ^strings.Builder, t: time.Time) {
	y, m, d := time.date(t)
	h, min, s := time.clock_from_time(t)
	fmt.sbprintf(sb, "%4d-%02d-%02d %02d:%02d:%02d", y, int(m), d, h, min, s)
}

humanize_time_sb :: proc(sb: ^strings.Builder, ts_sec: u32) {
	now := time.now()
	ts := time.unix(i64(ts_sec), 0)
	diff := time.diff(ts, now)

	secs := i64(time.duration_seconds(diff))
	if secs < 0 {
		secs = -secs
	}

	mins := secs / 60
	hours := mins / 60
	days := hours / 24

	if secs < 60 {
		fmt.sbprintf(sb, "%ds ago", secs)
	} else if mins < 60 {
		fmt.sbprintf(sb, "%dm ago", mins)
	} else if hours < 24 {
		fmt.sbprintf(sb, "%dh ago", hours)
	} else if days < 7 {
		fmt.sbprintf(sb, "%dd ago", days)
	} else if days < 30 {
		fmt.sbprintf(sb, "%dw ago", days / 7)
	} else if days < 365 {
		fmt.sbprintf(sb, "%dmo ago", days / 30)
	} else {
		fmt.sbprintf(sb, "%dy ago", days / 365)
	}
}


humanize_duration_sb :: proc(sb: ^strings.Builder, duration_ms: u32) {
	if duration_ms >= 1000 {
		fmt.sbprintf(sb, "%fs", f32(duration_ms) / 1000)
	} else {
		fmt.sbprintf(sb, "%dms", duration_ms)

	}
}

