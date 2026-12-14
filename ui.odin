package main

import "console"
import "core:fmt"
import "core:strings"
import "session"
import "settings"
import "text_input"
import "tool_policy"
import "widgets"

MIN_HISTORY_PANEL_HEIGHT :: 3
MIN_INPUT_PANEL_HEIGHT :: 3
MAX_INPUT_PANEL_VISIBLE_LINES :: 5

App_Layout :: struct {
	historyPanel: console.Region,
	inputPanel:   console.Region,
	statusBar:    console.Region,
}

frame_glyphs := console.ASCII_Frame_Glyphs

HISTORY_TITLE :: " History "
INPUT_TITLE :: ""

compute_app_layout :: proc(rows, columns, inputLines: int) -> App_Layout {
	row_count := rows
	if row_count < 3 {
		row_count = 3
	}
	column_count := columns
	if column_count < 1 {
		column_count = 1
	}
	line_count := inputLines
	if line_count < 1 {
		line_count = 1
	}

	status_row := row_count
	available_panel_height := row_count - 1
	input_height := line_count + 2
	if input_height < MIN_INPUT_PANEL_HEIGHT {
		input_height = MIN_INPUT_PANEL_HEIGHT
	}

	max_input_height := available_panel_height - MIN_HISTORY_PANEL_HEIGHT
	if max_input_height < MIN_INPUT_PANEL_HEIGHT {
		max_input_height = MIN_INPUT_PANEL_HEIGHT
	}
	if max_input_height > MAX_INPUT_PANEL_VISIBLE_LINES + 2 {
		max_input_height = MAX_INPUT_PANEL_VISIBLE_LINES + 2
	}
	if input_height > max_input_height {
		input_height = max_input_height
	}

	history_height := available_panel_height - input_height
	if history_height < 1 {
		history_height = 1
	}

	return App_Layout {
		historyPanel = console.Region {
			top_row = 1,
			left_column = 1,
			bottom_row = history_height,
			right_column = column_count,
		},
		inputPanel = console.Region {
			top_row = history_height + 1,
			left_column = 1,
			bottom_row = available_panel_height,
			right_column = column_count,
		},
		statusBar = console.Region {
			top_row = status_row,
			left_column = 1,
			bottom_row = status_row,
			right_column = column_count,
		},
	}
}

render_app_frame_sequence :: proc(
	state: ^App_State,
	rows, columns: int,
	allocator := context.allocator,
) -> string {
	input_width := input_content_width(columns)
	input_lines := wrapped_text_line_count(
		text_input.input_buffer_string(&state.input),
		input_width,
	)
	layout := compute_app_layout(rows, columns, input_lines)
	batch := console.batch_init(allocator)
	defer console.batch_destroy(&batch)

	console.batch_write_sequence(&batch, console.clear_screen_home_sequence())
	console.batch_draw_panel(
		&batch,
		console.Panel {
			region = layout.historyPanel,
			title = HISTORY_TITLE,
			fill_interior = true,
			frame_glyphs = frame_glyphs,
			edges = console.Frame_Edges_Explicit,
		},
	)
	console.batch_draw_panel(
		&batch,
		console.Panel {
			region = layout.inputPanel,
			title = INPUT_TITLE,
			fill_interior = true,
			frame_glyphs = frame_glyphs,
			edges = console.Frame_Edge_Top,
		},
	)

	render_history(
		&batch,
		console.panel_interior(console.Panel{region = layout.historyPanel}),
		state,
	)
	render_input(&batch, console.panel_interior(console.Panel{region = layout.inputPanel}), state)
	for i := 0; i < len(state.overlayStack); i += 1 {
		switch v in state.overlayStack[i] {
		case Config_Overlay:
			render_config_modal(&batch, layout.historyPanel, state)
		case Approval_Overlay:
			render_approval_modal(&batch, layout.historyPanel, state)
		case widgets.Context_Menu:
			menu := v
			widgets.dropdown_core_render(&batch, &menu.core)
			state.overlayStack[i] = menu
		case widgets.Dropdown_List:
			list := v
			widgets.dropdown_core_render(&batch, &list.core)
			state.overlayStack[i] = list
		}
	}
	render_status(&batch, layout.statusBar, state)

	return console.batch_sequence(&batch)
}

render_approval_modal :: proc(batch: ^console.Batch, parent: console.Region, state: ^App_State) {
	modal := config_modal_region(parent)
	panel := console.Panel {
		region        = modal,
		title         = " Tool Permission ",
		fill_interior = true,
		frame_glyphs  = frame_glyphs,
	}
	console.batch_draw_panel(batch, panel)
	interior := console.panel_interior(panel)
	width := console.region_width(interior)
	if width <= 0 {
		return
	}

	row := interior.top_row
	userRun := state.approvalView.active && state.approvalView.userRun
	question := "Approve this tool call?"
	if userRun {
		question = "This command needs elevated privileges. Run it in your terminal?"
	}
	write_clipped_line(batch, row, interior.left_column, width, question)
	row += 2
	if state.approvalView.active {
		action := state.approvalView.action
		write_clipped_line(
			batch,
			row,
			interior.left_column,
			width,
			approval_effect_label(action.effect),
		)
		row += 1
		switch action.effect {
		case .Read, .Write:
			displayPath := approval_display_text(action.targetPath, context.temp_allocator)
			write_clipped_line(batch, row, interior.left_column, width, displayPath)
		case .Execute:
			displayCommand := approval_display_text(action.command, context.temp_allocator)
			write_clipped_line(batch, row, interior.left_column, width, displayCommand)
			row += 1
			displayDirectory := approval_display_text(
				action.workingDirectory,
				context.temp_allocator,
			)
			write_clipped_line(batch, row, interior.left_column, width, displayDirectory)
		}
		row += 2
		showSafetyAdvice :=
			action.effect == .Execute || state.session.approvalMethod == .Approve_Safe
		if showSafetyAdvice {
			adviceRegion := interior
			adviceRegion.top_row = row
			adviceRegion.bottom_row = interior.bottom_row - 4
			if !app_approval_safety_ready(state) {
				write_clipped_line(
					batch,
					row,
					interior.left_column,
					width,
					"Safety advice: assessing action...",
				)
				row += 1
			} else if state.approvalView.safety.status == .Unavailable {
				write_clipped_line(
					batch,
					row,
					interior.left_column,
					width,
					"Safety advice: unavailable",
				)
				row += 1
			} else {
				advice := app_approval_safety_advice(state)
				if advice != "" {
					write_clipped_line(batch, row, interior.left_column, width, "Safety advice:")
					row += 1
					adviceRegion.top_row = row
					row += write_wrapped_line(batch, adviceRegion, row, advice)
				}
			}
			row += 1
		}
	}

	labels := [4]string{"Allow once", "Allow session", "Allow always", "Deny"}
	choices := [4]session.Approval_Choice{.Allow_Once, .Allow_Session, .Allow_Always, .Deny}
	shownLabels := labels[:]
	shownChoices := choices[:]
	if userRun {
		labels[0] = "Run in my terminal"
		labels[1] = "Deny"
		choices[1] = .Deny
		shownLabels = labels[:2]
		shownChoices = choices[:2]
	}
	for label, index in shownLabels {
		if row > interior.bottom_row {
			break
		}
		prefix := "  "
		selected := state.approvalView.choice == shownChoices[index]
		if app_approval_safety_ready(state) && selected {
			prefix = "> "
		}
		line := strings.concatenate({prefix, label}, context.temp_allocator)
		write_clipped_line(batch, row, interior.left_column, width, line)
		row += 1
	}
}

approval_effect_label :: proc(effect: tool_policy.Permission_Effect) -> string {
	switch effect {
	case .Read:
		return "Read"
	case .Write:
		return "Write"
	case .Execute:
		return "Run command"
	}
	return "Tool"
}

approval_display_text :: proc(text: string, allocator := context.allocator) -> string {
	builder: strings.Builder
	strings.builder_init(&builder, allocator)
	hex := "0123456789ABCDEF"
	for index := 0; index < len(text); index += 1 {
		value := text[index]
		switch value {
		case '\n':
			strings.write_string(&builder, "\\n")
		case '\r':
			strings.write_string(&builder, "\\r")
		case '\t':
			strings.write_string(&builder, "\\t")
		case 0x1b:
			strings.write_string(&builder, "\\e")
		case:
			if value < 0x20 || value == 0x7f {
				strings.write_string(&builder, "\\x")
				strings.write_byte(&builder, hex[value >> 4])
				strings.write_byte(&builder, hex[value & 0x0f])
			} else {
				strings.write_byte(&builder, value)
			}
		}
	}
	return strings.to_string(builder)
}

render_app_input_panel_sequence :: proc(
	state: ^App_State,
	rows, columns: int,
	allocator := context.allocator,
) -> string {
	input_width := input_content_width(columns)
	input_lines := wrapped_text_line_count(
		text_input.input_buffer_string(&state.input),
		input_width,
	)
	layout := compute_app_layout(rows, columns, input_lines)
	batch := console.batch_init(allocator)
	defer console.batch_destroy(&batch)

	console.batch_draw_panel(
		&batch,
		console.Panel {
			region = layout.inputPanel,
			title = INPUT_TITLE,
			fill_interior = true,
			frame_glyphs = frame_glyphs,
			edges = console.Frame_Edge_Top,
		},
	)
	render_input(&batch, console.panel_interior(console.Panel{region = layout.inputPanel}), state)

	return console.batch_sequence(&batch)
}

render_app_history_panel_sequence :: proc(
	state: ^App_State,
	rows, columns: int,
	allocator := context.allocator,
) -> string {
	input_width := input_content_width(columns)
	input_lines := wrapped_text_line_count(
		text_input.input_buffer_string(&state.input),
		input_width,
	)
	layout := compute_app_layout(rows, columns, input_lines)
	batch := console.batch_init(allocator)
	defer console.batch_destroy(&batch)

	console.batch_draw_panel(
		&batch,
		console.Panel {
			region = layout.historyPanel,
			title = HISTORY_TITLE,
			fill_interior = true,
			frame_glyphs = frame_glyphs,
			edges = console.Frame_Edges_Explicit,
		},
	)
	render_history(
		&batch,
		console.panel_interior(console.Panel{region = layout.historyPanel}),
		state,
	)

	return console.batch_sequence(&batch)
}

render_history :: proc(batch: ^console.Batch, region: console.Region, state: ^App_State) {
	if state.screen == .Setup {
		render_setup(batch, region, state)
		return
	}

	lines_available := console.region_height(region)
	if lines_available <= 0 || len(state.history) == 0 {
		return
	}

	width := console.region_width(region)
	total_lines := history_line_count(state, width)
	maximum_offset := total_lines - lines_available
	if maximum_offset < 0 {
		maximum_offset = 0
	}
	if state.historyScrollOffset < 0 {
		state.historyScrollOffset = 0
	} else if state.historyScrollOffset > maximum_offset {
		state.historyScrollOffset = maximum_offset
	}

	first_visible_line := total_lines - lines_available - state.historyScrollOffset
	if first_visible_line < 0 {
		first_visible_line = 0
	}
	last_visible_line := first_visible_line + lines_available
	entry_first_line := 0
	row := region.top_row
	for index := 0; index < len(state.history) && row <= region.bottom_row; index += 1 {
		entry_line_count := history_entry_line_count(state, index, width)
		entry_last_line := entry_first_line + entry_line_count
		if entry_last_line > first_visible_line && entry_first_line < last_visible_line {
			skip_lines := first_visible_line - entry_first_line
			if skip_lines < 0 {
				skip_lines = 0
			}
			visible_lines := entry_last_line - entry_first_line - skip_lines
			remaining_visible := last_visible_line - (entry_first_line + skip_lines)
			if visible_lines > remaining_visible {
				visible_lines = remaining_visible
			}
			line := history_display_line(state, index, context.temp_allocator)
			row += write_text_lines_from_row_window(
				batch,
				region,
				row,
				line,
				skip_lines,
				visible_lines,
			)
		}
		entry_first_line = entry_last_line
	}
	render_history_selection(batch, region, state, first_visible_line)
}

render_history_selection :: proc(
	batch: ^console.Batch,
	region: console.Region,
	state: ^App_State,
	firstVisibleLine: int,
) {
	if !app_has_history_selection(state) {
		return
	}

	startLine, startColumn, endLine, endColumn := app_history_selection_bounds(state)
	originalStartLine := startLine
	originalEndLine := endLine
	visibleEnd := firstVisibleLine + console.region_height(region)
	if startLine < firstVisibleLine {
		startLine = firstVisibleLine
	}
	if endLine >= visibleEnd {
		endLine = visibleEnd - 1
	}
	for lineNumber := startLine; lineNumber <= endLine; lineNumber += 1 {
		text, ok := history_visual_line(
			state,
			console.region_width(region),
			lineNumber,
			context.temp_allocator,
		)
		if !ok {
			continue
		}

		selectionStart := 0
		selectionEnd := text_input.unicode_text_width(text)
		if lineNumber == originalStartLine {
			selectionStart = startColumn - region.left_column
		}
		if lineNumber == originalEndLine {
			selectionEnd = endColumn - region.left_column
		}
		if selectionStart < 0 {
			selectionStart = 0
		}
		if selectionEnd < selectionStart {
			continue
		}

		column := 0
		for byteIndex := 0; byteIndex < len(text); {
			next := text_input.unicode_next_grapheme_offset(text, byteIndex)
			if next <= byteIndex {
				break
			}
			graphemeWidth := text_input.unicode_grapheme_width_at(text, byteIndex)
			if column + graphemeWidth > selectionStart && column < selectionEnd {
				console.batch_move_to(
					batch,
					region.top_row + lineNumber - firstVisibleLine,
					region.left_column + column,
				)
				render_input_selection_cell(batch, text[byteIndex:next])
			}
			column += graphemeWidth
			byteIndex = next
		}
	}
}

history_line_count :: proc(state: ^App_State, width: int) -> int {
	total := 0
	for index := 0; index < len(state.history); index += 1 {
		total += history_entry_line_count(state, index, width)
	}
	return total
}

history_entry_line_count :: proc(state: ^App_State, index, width: int) -> int {
	entry := &state.history[index]
	if entry.cachedLineWidth == width && entry.cachedLineCount > 0 {
		return entry.cachedLineCount
	}

	line := history_display_line(state, index, context.temp_allocator)
	entry.cachedLineWidth = width
	entry.cachedLineCount = wrapped_text_line_count(line, width)
	return entry.cachedLineCount
}

history_display_line :: proc(
	state: ^App_State,
	index: int,
	allocator := context.allocator,
) -> string {
	if session.session_turn_active(state.session) && index == state.assistantHistoryIndex {
		spinnerFrame := app_assistant_spinner_frame(state)
		if spinnerFrame != "" {
			return history_entry_line(
				History_Entry{role = .Assistant, content = spinnerFrame},
				allocator,
			)
		}
	}
	return history_entry_line(state.history[index], allocator)
}

render_setup :: proc(batch: ^console.Batch, region: console.Region, state: ^App_State) {
	text := "Setup\nEnter Ollama endpoint, or press Enter for http://localhost:11434."
	if state.setupStep == .API_Key {
		text = "Setup\nEnter optional API key, or press Enter to skip."
	}
	write_text_lines(batch, region, text)
}

render_config_modal :: proc(batch: ^console.Batch, parent: console.Region, state: ^App_State) {
	modal := config_modal_region(parent)
	panel := console.Panel {
		region        = modal,
		title         = " Configuration ",
		fill_interior = true,
		frame_glyphs  = frame_glyphs,
	}
	console.batch_draw_panel(batch, panel)

	interior := console.panel_interior(panel)
	if console.region_width(interior) <= 0 || console.region_height(interior) <= 0 {
		return
	}
	categoryRegion, dividerColumn, settingsRegion, footerRow := config_modal_regions(interior)
	render_config_categories(batch, categoryRegion, state)
	if dividerColumn >= interior.left_column && dividerColumn <= interior.right_column {
		for row := interior.top_row; row < footerRow; row += 1 {
			console.batch_move_to(batch, row, dividerColumn)
			console.batch_write_text(batch, "|")
		}
	}
	render_config_settings(batch, settingsRegion, state)
	if footerRow <= interior.bottom_row {
		write_clipped_line(
			batch,
			footerRow,
			interior.left_column,
			console.region_width(interior),
			config_modal_footer(state),
		)
	}
}

config_modal_region :: proc(parent: console.Region) -> console.Region {
	normalized := console.region_normalized(parent)
	parentWidth := console.region_width(normalized)
	parentHeight := console.region_height(normalized)

	width := 88
	if parentWidth - 4 < width {
		width = parentWidth - 4
	}
	if width < 32 {
		width = parentWidth
	}
	if width < 1 {
		width = 1
	}

	height := 22
	if parentHeight - 2 < height {
		height = parentHeight - 2
	}
	if height < 7 {
		height = parentHeight
	}
	if height < 1 {
		height = 1
	}

	top := normalized.top_row + (parentHeight - height) / 2
	left := normalized.left_column + (parentWidth - width) / 2
	return console.Region {
		top_row = top,
		left_column = left,
		bottom_row = top + height - 1,
		right_column = left + width - 1,
	}
}

config_modal_regions :: proc(
	interior: console.Region,
) -> (
	console.Region,
	int,
	console.Region,
	int,
) {
	width := console.region_width(interior)
	categoryWidth := 20
	if width < 50 {
		categoryWidth = width / 3
	}
	if categoryWidth < 10 {
		categoryWidth = 10
	}
	if categoryWidth > width - 3 {
		categoryWidth = width - 3
	}
	if categoryWidth < 1 {
		categoryWidth = 1
	}
	divider := interior.left_column + categoryWidth
	settingsLeft := divider + 2
	if settingsLeft > interior.right_column {
		settingsLeft = interior.right_column
	}
	footer := interior.bottom_row
	return console.Region {
			top_row = interior.top_row,
			left_column = interior.left_column,
			bottom_row = footer - 1,
			right_column = divider - 1,
		},
		divider,
		console.Region {
			top_row = interior.top_row,
			left_column = settingsLeft,
			bottom_row = footer - 1,
			right_column = interior.right_column,
		},
		footer
}

render_config_categories :: proc(
	batch: ^console.Batch,
	region: console.Region,
	state: ^App_State,
) {
	width := console.region_width(region)
	if width <= 0 || region.top_row > region.bottom_row {
		return
	}
	write_clipped_line(batch, region.top_row, region.left_column, width, "Categories")
	categoryLabels := make(
		[dynamic]string,
		0,
		int(Config_Category.Skills) + 1,
		context.temp_allocator,
	)
	for categoryIndex := 0; categoryIndex <= int(Config_Category.Skills); categoryIndex += 1 {
		category := Config_Category(categoryIndex)
		append(&categoryLabels, config_category_label(category))
	}
	listRegion := region
	listRegion.top_row += 2
	widgets.list_render(
		batch,
		listRegion,
		categoryLabels[:],
		widgets.List_Render_Options {
			cursorIndex = int(state.configCategory),
			selectedIndex = int(state.configCategory),
			focused = state.configFocus == .Categories,
			showSelectedMarker = true,
		},
	)
}

config_category_label :: proc(category: Config_Category) -> string {
	switch category {
	case .Providers:
		return "Providers"
	case .Chat_Model:
		return "Chat Model"
	case .Embedding_Model:
		return "Embedding Model"
	case .Safety_Model:
		return "Safety Model"
	case .Advanced:
		return "Advanced"
	case .Skills:
		return "Skills"
	}
	return ""
}

render_config_settings :: proc(batch: ^console.Batch, region: console.Region, state: ^App_State) {
	width := console.region_width(region)
	if width <= 0 || region.top_row > region.bottom_row {
		return
	}
	if state.configEditing && state.configEditingSetting.id == .System_Prompt {
		console.batch_move_to(batch, region.top_row, region.left_column)
		write_config_active_text(batch, "System prompt")
		promptRegion := region
		promptRegion.top_row += 2
		render_text_editor(batch, promptRegion, &state.configEditor, state.cursorBlinkOn)
		return
	}
	write_clipped_line(
		batch,
		region.top_row,
		region.left_column,
		width,
		config_category_label(state.configCategory),
	)
	listTop := region.top_row + 2
	visibleRows := region.bottom_row - listTop + 1
	scrollOffset := 0
	if visibleRows > 0 {
		maxOffset := len(state.configSettings) - visibleRows
		if maxOffset < 0 {
			maxOffset = 0
		}
		if state.configSettingCursor >= visibleRows {
			scrollOffset = state.configSettingCursor - visibleRows + 1
		}
		if scrollOffset > maxOffset {
			scrollOffset = maxOffset
		}
	}
	row := listTop
	for setting, index in state.configSettings {
		if index < scrollOffset {
			continue
		}
		if row > region.bottom_row {
			break
		}
		if config_setting_is_editing(state, setting) {
			render_config_editing_setting(batch, row, region, state, setting, index)
		} else {
			prefix := "  "
			if state.configFocus == .Settings && index == state.configSettingCursor {
				prefix = "> "
			}
			write_clipped_line(
				batch,
				row,
				region.left_column,
				width,
				config_prefixed_line(prefix, config_setting_line(state, setting)),
			)
		}
		row += 1
	}
}

config_setting_is_editing :: proc(state: ^App_State, setting: Config_Setting) -> bool {
	return(
		state.configEditing &&
		setting.id == state.configEditingSetting.id &&
		setting.providerIndex == state.configEditingSetting.providerIndex \
	)
}

render_config_editing_setting :: proc(
	batch: ^console.Batch,
	row: int,
	region: console.Region,
	state: ^App_State,
	setting: Config_Setting,
	index: int,
) {
	width := console.region_width(region)
	if width <= 0 {
		return
	}

	prefix := "  "
	if state.configFocus == .Settings && index == state.configSettingCursor {
		prefix = "> "
	}
	label := strings.concatenate({config_setting_label(setting.id), ": "}, context.temp_allocator)
	console.batch_move_to(batch, row, region.left_column)
	console.batch_write_text(batch, prefix)
	labelWidth := text_display_width(prefix) + text_display_width(label)
	if labelWidth >= width {
		write_clipped_line(
			batch,
			row,
			region.left_column,
			width,
			config_prefixed_line(prefix, label),
		)
		return
	}
	write_config_active_text(batch, label)
	render_inline_editable_value(
		batch,
		width - labelWidth,
		&state.configEditor.buffer,
		state.cursorBlinkOn,
	)
}

config_active_field_style :: proc() -> console.Style {
	return console.Style {
		foreground = .Black,
		background = .Bright_Blue,
		use_foreground = true,
		use_background = true,
	}
}

write_config_active_text :: proc(batch: ^console.Batch, text: string) {
	console.batch_write_styled_text(batch, config_active_field_style(), text)
}

render_inline_editable_value :: proc(
	batch: ^console.Batch,
	width: int,
	buffer: ^text_input.Input_Buffer,
	cursorVisible: bool,
) {
	if width <= 0 {
		return
	}

	text := text_input.input_buffer_string(buffer)
	cursorPosition := text_input.input_buffer_cursor_position(buffer)
	selectionStart := text_input.input_buffer_selection_start(buffer)
	selectionEnd := text_input.input_buffer_selection_end(buffer)
	graphemeCount := text_input.unicode_grapheme_count(text)
	startGrapheme := inline_editable_viewport_start(text, cursorPosition, width)
	index := text_input.unicode_grapheme_to_byte_offset(text, startGrapheme)
	grapheme := startGrapheme
	remaining := width

	for index < len(text) && remaining > 0 {
		next := text_input.unicode_next_grapheme_offset(text, index)
		graphemeWidth := text_input.unicode_grapheme_width_at(text, index)
		if next <= index || graphemeWidth > remaining {
			break
		}
		cell := text[index:next]
		if cursorVisible && grapheme == cursorPosition {
			render_input_cursor_cell(batch, cell)
		} else if grapheme >= selectionStart && grapheme < selectionEnd {
			render_input_selection_cell(batch, cell)
		} else {
			write_config_active_text(batch, cell)
		}
		remaining -= graphemeWidth
		index = next
		grapheme += 1
	}

	if cursorVisible && cursorPosition == graphemeCount && remaining > 0 {
		render_input_cursor_cell(batch, " ")
	}
}

inline_editable_viewport_start :: proc(text: string, cursorPosition, width: int) -> int {
	graphemeCount := text_input.unicode_grapheme_count(text)
	cursor := cursorPosition
	if cursor < 0 {
		cursor = 0
	}
	if cursor > graphemeCount {
		cursor = graphemeCount
	}

	used := 1
	if cursor < graphemeCount {
		cursorOffset := text_input.unicode_grapheme_to_byte_offset(text, cursor)
		used = text_input.unicode_grapheme_width_at(text, cursorOffset)
	}
	start := cursor
	for start > 0 {
		previousOffset := text_input.unicode_grapheme_to_byte_offset(text, start - 1)
		previousWidth := text_input.unicode_grapheme_width_at(text, previousOffset)
		if used + previousWidth > width {
			break
		}
		used += previousWidth
		start -= 1
	}
	return start
}

config_setting_line :: proc(state: ^App_State, setting: Config_Setting) -> string {
	if config_setting_is_editing(state, setting) {
		return widgets.setting_row_value(
			config_setting_label(setting.id),
			widgets.text_editor_string(&state.configEditor),
			context.temp_allocator,
		)
	}

	if (setting.id == .Chat_Model ||
		   setting.id == .Embedding_Model ||
		   setting.id == .Safety_Model) &&
	   setting.modelIndex >= 0 &&
	   setting.modelIndex < len(state.models) {
		entry := state.models[setting.modelIndex]
		selected := false
		if setting.id == .Chat_Model &&
		   entry.providerName == state.config.selectedProvider &&
		   entry.model == state.config.selectedModel {
			selected = true
		}
		if setting.id == .Embedding_Model &&
		   entry.providerName == state.config.embeddingProvider &&
		   entry.model == state.config.embeddingModel {
			selected = true
		}
		if setting.id == .Safety_Model &&
		   entry.providerName == state.config.safetyProvider &&
		   entry.model == state.config.safetyModel {
			selected = true
		}
		label := strings.concatenate(
			{entry.providerName, " / ", entry.model},
			context.temp_allocator,
		)
		return widgets.setting_row_option(label, selected, context.temp_allocator)
	}
	if setting.id == .Tool_Continuations {
		return widgets.setting_row_value(
			"Tool continuation limit",
			fmt.tprintf("%d", state.config.toolContinuations),
			context.temp_allocator,
		)
	}
	if setting.id == .Connect_Timeout {
		return widgets.setting_row_value(
			"Connect timeout (seconds)",
			fmt.tprintf("%d", state.config.connectTimeoutSeconds),
			context.temp_allocator,
		)
	}
	if setting.id == .Stall_Timeout {
		return widgets.setting_row_value(
			"Stall timeout (seconds)",
			fmt.tprintf("%d", state.config.stallTimeoutSeconds),
			context.temp_allocator,
		)
	}
	if setting.id == .Approval_Method {
		return widgets.setting_row_choice(
			"Approval method",
			approval_method_label(state.config.approvalMethod),
			context.temp_allocator,
		)
	}
	if setting.id == .Privilege_Escalation {
		return widgets.setting_row_choice(
			"Privilege escalation",
			privilege_escalation_label(state.config.escalation.policy),
			context.temp_allocator,
		)
	}
	if setting.id == .System_Prompt_Mode {
		return widgets.setting_row_choice(
			"System prompt mode",
			system_prompt_mode_label(state.config.systemPromptMode),
			context.temp_allocator,
		)
	}
	if setting.id == .System_Prompt {
		value := "Default"
		if state.config.systemPrompt != "" {
			value = "Customized"
		}
		return widgets.setting_row_value("System prompt", value, context.temp_allocator)
	}
	if setting.id == .Reset_System_Prompt {
		return widgets.setting_row_button("Reset system prompt", context.temp_allocator)
	}
	if setting.id == .Skill_Toggle {
		skill, ok := settings.skill_registry_skill_at(&state.session.skills, setting.skillIndex)
		if ok {
			return widgets.setting_row_checkbox(
				settings.skill_name(skill),
				app_skill_enabled(state, skill),
				context.temp_allocator,
			)
		}
	}
	if setting.id == .Refresh_Skills {
		return widgets.setting_row_button("Refresh skills", context.temp_allocator)
	}
	if setting.id == .Skill_Warning {
		diagnostic, ok := settings.skill_registry_diagnostic_at(
			&state.session.skills,
			setting.skillIndex,
		)
		if ok {
			return widgets.setting_row_value(
				"Warning",
				strings.concatenate(
					{diagnostic.path, ": ", diagnostic.message},
					context.temp_allocator,
				),
				context.temp_allocator,
			)
		}
	}
	if setting.providerIndex < 0 || setting.providerIndex >= len(state.config.providers) {
		return config_setting_label(setting.id)
	}

	provider := state.config.providers[setting.providerIndex]
	#partial switch setting.id {
	case .Provider:
		return widgets.setting_row_choice("Provider", provider.name, context.temp_allocator)
	case .Provider_Name:
		return widgets.setting_row_value("Name", provider.name, context.temp_allocator)
	case .Provider_Type:
		return widgets.setting_row_choice(
			"Type",
			settings.provider_type_to_string(provider.type),
			context.temp_allocator,
		)
	case .Provider_Endpoint:
		return widgets.setting_row_value("Endpoint", provider.endpoint, context.temp_allocator)
	case .Provider_API_Key:
		return widgets.setting_row_value(
			"API key",
			config_masked_value(provider.apiKey),
			context.temp_allocator,
		)
	case .Provider_Model:
		return widgets.setting_row_value(
			"Configured model",
			provider.model,
			context.temp_allocator,
		)
	case .Provider_Context_Window:
		return widgets.setting_row_value(
			"Context window tokens",
			fmt.tprintf(
				"%d",
				settings.config_context_window_tokens(
					state.config,
					provider.name,
					provider.model,
				),
			),
			context.temp_allocator,
		)
	case .Provider_Enabled:
		return widgets.setting_row_checkbox("Enabled", provider.enabled, context.temp_allocator)
	case .Refresh_Models, .Add_Provider, .Remove_Provider:
		return widgets.setting_row_button(config_setting_label(setting.id), context.temp_allocator)
	case:
		return config_setting_label(setting.id)
	}
	return config_setting_label(setting.id)
}

config_prefixed_line :: proc(prefix, text: string, allocator := context.temp_allocator) -> string {
	builder: strings.Builder
	strings.builder_init(&builder, allocator)
	strings.write_string(&builder, prefix)
	strings.write_string(&builder, text)
	return strings.to_string(builder)
}

config_setting_label :: proc(id: Config_Setting_ID) -> string {
	switch id {
	case .Provider:
		return "Provider"
	case .Provider_Name:
		return "Name"
	case .Provider_Type:
		return "Type"
	case .Provider_Endpoint:
		return "Endpoint"
	case .Provider_API_Key:
		return "API key"
	case .Provider_Model:
		return "Configured model"
	case .Provider_Context_Window:
		return "Context window tokens"
	case .Provider_Enabled:
		return "Enabled"
	case .Refresh_Models:
		return "Refresh models"
	case .Add_Provider:
		return "Add provider"
	case .Remove_Provider:
		return "Remove provider"
	case .Chat_Model:
		return "Chat model"
	case .Embedding_Model:
		return "Embedding model"
	case .Safety_Model:
		return "Safety model"
	case .Approval_Method:
		return "Approval method"
	case .Privilege_Escalation:
		return "Privilege escalation"
	case .Tool_Continuations:
		return "Tool continuation limit"
	case .Connect_Timeout:
		return "Connect timeout"
	case .Stall_Timeout:
		return "Stall timeout"
	case .System_Prompt_Mode:
		return "System prompt mode"
	case .System_Prompt:
		return "System prompt"
	case .Reset_System_Prompt:
		return "Reset system prompt"
	case .Skill_Toggle:
		return "Skill"
	case .Refresh_Skills:
		return "Refresh skills"
	case .Skill_Warning:
		return "Warning"
	}
	return ""
}

approval_method_label :: proc(method: settings.Approval_Method) -> string {
	switch method {
	case .Always_Ask:
		return "Always ask"
	case .Approve_Safe:
		return "Approve SAFE"
	case .Approve_All:
		return "Approve all"
	case .Deny_All:
		return "Deny all"
	}
	return "Always ask"
}

privilege_escalation_label :: proc(policy: tool_policy.Escalation_Policy) -> string {
	switch policy {
	case .Deny:
		return "Deny"
	case .Deny_Strict:
		return "Deny (strict)"
	case .Ask_User:
		return "Ask me to run it"
	case .Allow:
		return "Allow with approval"
	}
	return "Deny"
}

system_prompt_mode_label :: proc(mode: settings.System_Prompt_Mode) -> string {
	switch mode {
	case .Append:
		return "Append"
	case .Replace:
		return "Replace"
	}
	return "Append"
}

config_masked_value :: proc(value: string) -> string {
	if value == "" {
		return "(not set)"
	}
	return "********"
}

config_modal_footer :: proc(state: ^App_State) -> string {
	if state.configEditing {
		if state.configEditingSetting.id == .System_Prompt {
			return "Enter newline  Ctrl-S save  Esc cancel"
		}
		return "Enter save  Esc cancel  Ctrl-A/Ctrl-E move cursor"
	}
	return "Arrows move  Tab change pane  Enter select/edit  Esc close"
}

render_input :: proc(batch: ^console.Batch, region: console.Region, state: ^App_State) {
	render_editable_input_buffer(
		batch,
		region,
		&state.input,
		len(state.overlayStack) == 0 && state.cursorBlinkOn,
	)
}

render_text_editor :: proc(
	batch: ^console.Batch,
	region: console.Region,
	editor: ^widgets.Text_Editor,
	cursorVisible: bool,
) {
	render_editable_input_buffer(batch, region, &editor.buffer, cursorVisible)
}

render_editable_input_buffer :: proc(
	batch: ^console.Batch,
	region: console.Region,
	buffer: ^text_input.Input_Buffer,
	cursorVisible: bool,
) {
	text := text_input.input_buffer_string(buffer)
	realCursorPosition := text_input.input_buffer_cursor_position(buffer)
	cursorPosition := -1
	if cursorVisible {
		cursorPosition = realCursorPosition
	}
	skipRows := input_scroll_offset_for_cursor(
		text,
		realCursorPosition,
		console.region_width(region),
		console.region_height(region),
	)
	render_input_with_cursor(
		batch,
		region,
		text,
		cursorPosition,
		text_input.input_buffer_selection_start(buffer),
		text_input.input_buffer_selection_end(buffer),
		skipRows,
	)
}

// input_scroll_offset_for_cursor picks how many leading wrapped rows to skip
// so the cursor's row stays inside a viewport of `visibleRows` height,
// auto-scrolling to follow the cursor. Derived fresh from the cursor
// position and content on every render; no persisted scroll state.
input_scroll_offset_for_cursor :: proc(
	text: string,
	cursorGraphemeIndex, width, visibleRows: int,
) -> int {
	if visibleRows <= 0 {
		return 0
	}
	row, _, totalRows := input_wrapped_cursor_row_column(text, cursorGraphemeIndex, width)
	maxOffset := totalRows - visibleRows
	if maxOffset < 0 {
		maxOffset = 0
	}
	offset := row - visibleRows + 1
	if offset < 0 {
		offset = 0
	}
	if offset > maxOffset {
		offset = maxOffset
	}
	return offset
}

render_input_with_cursor :: proc(
	batch: ^console.Batch,
	region: console.Region,
	text: string,
	cursorPosition: int,
	selectionStart, selectionEnd, skipRows: int,
) {
	width := console.region_width(region)
	if width <= 0 {
		return
	}

	visibleRows := console.region_height(region)
	visualRow := 0
	start := 0
	lineStartGrapheme := 0
	for index := 0; index <= len(text) && visualRow - skipRows <= visibleRows; index += 1 {
		if index == len(text) || text[index] == '\n' || text[index] == '\r' {
			lineGraphemes := text_input.unicode_grapheme_count(text[start:index])
			cursorInLine := -1
			if cursorPosition >= lineStartGrapheme &&
			   cursorPosition <= lineStartGrapheme + lineGraphemes {
				cursorInLine = cursorPosition - lineStartGrapheme
			}
			visualRow += render_wrapped_input_line(
				batch,
				region,
				visualRow,
				skipRows,
				text[start:index],
				cursorInLine,
				selectionStart - lineStartGrapheme,
				selectionEnd - lineStartGrapheme,
			)
			start = index + 1
			lineStartGrapheme += lineGraphemes + 1
		}
	}
}

render_wrapped_input_line :: proc(
	batch: ^console.Batch,
	region: console.Region,
	visualRowStart, skipRows: int,
	text: string,
	cursorInLine: int,
	selectionStart, selectionEnd: int,
) -> int {
	width := console.region_width(region)
	if width <= 0 {
		return 0
	}

	if len(text) == 0 {
		screenRow := region.top_row + (visualRowStart - skipRows)
		if visualRowStart >= skipRows && screenRow <= region.bottom_row {
			console.batch_move_to(batch, screenRow, region.left_column)
			if cursorInLine == 0 {
				render_input_cursor_cell(batch, " ")
			}
		}
		return 1
	}

	visualRow := visualRowStart
	rows_written := 0
	start := 0
	startGrapheme := 0
	for start < len(text) {
		finish, next := wrapped_text_slice(text, start, width)
		sliceGraphemes := text_input.unicode_grapheme_count(text[start:finish])
		nextGraphemes := text_input.unicode_grapheme_count(text[start:next])
		cursorInSlice := -1
		if cursorInLine >= startGrapheme && cursorInLine <= startGrapheme + nextGraphemes {
			cursorInSlice = cursorInLine - startGrapheme
			if cursorInSlice > sliceGraphemes {
				cursorInSlice = sliceGraphemes
			}
		}
		screenRow := region.top_row + (visualRow - skipRows)
		if visualRow >= skipRows && screenRow <= region.bottom_row {
			render_input_slice(
				batch,
				region,
				screenRow,
				text,
				start,
				finish,
				next,
				cursorInSlice,
				selectionStart - startGrapheme,
				selectionEnd - startGrapheme,
			)
		}
		visualRow += 1
		rows_written += 1
		if next <= start {
			break
		}
		startGrapheme += nextGraphemes
		start = next
	}
	return rows_written
}


render_input_slice :: proc(
	batch: ^console.Batch,
	region: console.Region,
	row: int,
	text: string,
	start, finish, next, cursorInLine, selectionStart, selectionEnd: int,
) {
	width := console.region_width(region)
	console.batch_move_to(batch, row, region.left_column)
	slice := text[start:finish]
	sliceGraphemes := text_input.unicode_grapheme_count(slice)
	if selectionEnd > selectionStart {
		for grapheme := 0; grapheme < sliceGraphemes; grapheme += 1 {
			graphemeStart, graphemeFinish := text_input.unicode_grapheme_byte_range(
				slice,
				grapheme,
			)
			if grapheme == cursorInLine {
				render_input_cursor_cell(batch, slice[graphemeStart:graphemeFinish])
			} else if grapheme >= selectionStart && grapheme < selectionEnd {
				render_input_selection_cell(batch, slice[graphemeStart:graphemeFinish])
			} else {
				console.batch_write_text(batch, slice[graphemeStart:graphemeFinish])
			}
		}
		if cursorInLine == sliceGraphemes {
			cursorColumn := text_input.unicode_text_width(slice)
			if cursorColumn >= width {
				cursorColumn = width - 1
				console.batch_move_to(batch, row, region.left_column + cursorColumn)
			}
			render_input_cursor_cell(batch, " ")
		}
		return
	}
	if cursorInLine < 0 || cursorInLine > sliceGraphemes {
		console.batch_write_text(batch, text[start:finish])
		return
	}

	if cursorInLine < sliceGraphemes {
		cursorStart, cursorFinish := text_input.unicode_grapheme_byte_range(slice, cursorInLine)
		console.batch_write_text(batch, slice[:cursorStart])
		render_input_cursor_cell(batch, slice[cursorStart:cursorFinish])
		console.batch_write_text(batch, slice[cursorFinish:])
		return
	}

	console.batch_write_text(batch, slice)
	if cursorInLine == sliceGraphemes {
		cursorColumn := text_input.unicode_text_width(slice)
		if cursorColumn >= width {
			cursorColumn = width - 1
			console.batch_move_to(batch, row, region.left_column + cursorColumn)
		}
		render_input_cursor_cell(batch, " ")
	}
}

render_input_cursor_cell :: proc(batch: ^console.Batch, text: string) {
	console.batch_write_styled_text(
		batch,
		console.Style {
			foreground = .Black,
			background = .Bright_Cyan,
			use_foreground = true,
			use_background = true,
		},
		text,
	)
}

render_input_selection_cell :: proc(batch: ^console.Batch, text: string) {
	console.batch_write_styled_text(
		batch,
		console.Style {
			foreground = .Black,
			background = .Bright_Yellow,
			use_foreground = true,
			use_background = true,
		},
		text,
	)
}

render_status :: proc(batch: ^console.Batch, region: console.Region, state: ^App_State) {
	console.batch_fill_region(batch, region, ' ')
	width := console.region_width(region)
	if width <= 0 {
		return
	}
	contextUsage := app_context_usage_status_text(state, context.temp_allocator)
	contextUsage = right_clipped_text(contextUsage, width)
	contextWidth := text_display_width(contextUsage)
	if contextWidth > 0 {
		contextColumn := region.right_column - contextWidth + 1
		write_clipped_line(
			batch,
			region.top_row,
			region.left_column,
			contextColumn - region.left_column,
			state.status,
		)
		write_clipped_line(batch, region.top_row, contextColumn, contextWidth, contextUsage)
		return
	}
	write_clipped_line(batch, region.top_row, region.left_column, width, state.status)
}

text_display_width :: proc(text: string) -> int {
	width := 0
	for index := 0; index < len(text); {
		width += text_input.unicode_grapheme_width_at(text, index)
		next := text_input.unicode_next_grapheme_offset(text, index)
		if next <= index {
			break
		}
		index = next
	}
	return width
}

right_clipped_text :: proc(text: string, width: int) -> string {
	if width <= 0 || text == "" {
		return ""
	}
	totalWidth := text_display_width(text)
	start := 0
	for totalWidth > width && start < len(text) {
		graphemeWidth := text_input.unicode_grapheme_width_at(text, start)
		next := text_input.unicode_next_grapheme_offset(text, start)
		if next <= start {
			break
		}
		totalWidth -= graphemeWidth
		start = next
	}
	return text[start:]
}

history_entry_line :: proc(entry: History_Entry, allocator := context.allocator) -> string {
	builder: strings.Builder
	strings.builder_init(&builder, allocator)
	if entry.role != .Assistant {
		strings.write_string(&builder, history_role_label(entry.role))
		strings.write_string(&builder, ": ")
	}
	strings.write_string(&builder, entry.content)
	return strings.to_string(builder)
}

history_role_label :: proc(role: History_Role) -> string {
	switch role {
	case .System:
		return "system"
	case .User:
		return "user"
	case .Assistant:
		return ""
	case .Tool:
		return "tool"
	case .Subagent:
		return "subagent"
	case .Note:
		return "note"
	}
	return "system"
}

first_line :: proc(text: string) -> string {
	for index := 0; index < len(text); index += 1 {
		if text[index] == '\n' || text[index] == '\r' {
			return text[:index]
		}
	}
	return text
}

write_text_lines :: proc(batch: ^console.Batch, region: console.Region, text: string) {
	_ = write_text_lines_from_row(batch, region, region.top_row, text)
}

write_text_lines_from_row :: proc(
	batch: ^console.Batch,
	region: console.Region,
	start_row: int,
	text: string,
) -> int {
	width := console.region_width(region)
	if width <= 0 || start_row > region.bottom_row {
		return 0
	}

	row := start_row
	rows_written := 0
	start := 0
	for index := 0; index <= len(text) && row <= region.bottom_row; index += 1 {
		if index == len(text) || text[index] == '\n' || text[index] == '\r' {
			written := write_wrapped_line(batch, region, row, text[start:index])
			row += written
			rows_written += written
			start = index + 1
		}
	}
	return rows_written
}

write_text_lines_from_row_window :: proc(
	batch: ^console.Batch,
	region: console.Region,
	start_row: int,
	text: string,
	skip_lines, line_limit: int,
) -> int {
	width := console.region_width(region)
	if width <= 0 || start_row > region.bottom_row || line_limit <= 0 {
		return 0
	}

	row := start_row
	line_index := 0
	start := 0
	for index := 0; index <= len(text) && row <= region.bottom_row; index += 1 {
		if index != len(text) && text[index] != '\n' && text[index] != '\r' {
			continue
		}

		logical_line := text[start:index]
		if len(logical_line) == 0 {
			if line_index >= skip_lines && row <= region.bottom_row {
				console.batch_move_to(batch, row, region.left_column)
				row += 1
			}
			line_index += 1
		} else {
			wrapped_start := 0
			for wrapped_start < len(logical_line) && row <= region.bottom_row {
				finish, next := wrapped_text_slice(logical_line, wrapped_start, width)
				if line_index >= skip_lines {
					console.batch_move_to(batch, row, region.left_column)
					console.batch_write_text(batch, logical_line[wrapped_start:finish])
					row += 1
				}
				line_index += 1
				if next <= wrapped_start {
					break
				}
				wrapped_start = next
			}
		}

		if row - start_row >= line_limit {
			break
		}
		start = index + 1
	}
	return row - start_row
}

write_wrapped_line :: proc(
	batch: ^console.Batch,
	region: console.Region,
	start_row: int,
	text: string,
) -> int {
	width := console.region_width(region)
	if width <= 0 || start_row > region.bottom_row {
		return 0
	}

	if len(text) == 0 {
		console.batch_move_to(batch, start_row, region.left_column)
		return 1
	}

	row := start_row
	rows_written := 0
	start := 0
	for start < len(text) && row <= region.bottom_row {
		finish, next := wrapped_text_slice(text, start, width)
		console.batch_move_to(batch, row, region.left_column)
		console.batch_write_text(batch, text[start:finish])
		row += 1
		rows_written += 1
		if next <= start {
			break
		}
		start = next
	}
	return rows_written
}

wrapped_text_line_count :: proc(text: string, width: int) -> int {
	if width <= 0 {
		return 0
	}

	line_count := 0
	start := 0
	for index := 0; index <= len(text); index += 1 {
		if index == len(text) || text[index] == '\n' || text[index] == '\r' {
			line_count += wrapped_logical_line_count(text[start:index], width)
			start = index + 1
		}
	}
	return line_count
}

wrapped_logical_line_count :: proc(text: string, width: int) -> int {
	if width <= 0 {
		return 0
	}
	if len(text) == 0 {
		return 1
	}

	line_count := 0
	start := 0
	for start < len(text) {
		_, next := wrapped_text_slice(text, start, width)
		line_count += 1
		if next <= start {
			break
		}
		start = next
	}
	return line_count
}

wrapped_text_slice :: proc(text: string, start, width: int) -> (finish, next: int) {
	finish = start
	next = start
	if width <= 0 || start >= len(text) {
		return
	}

	break_index := -1
	break_next := -1
	currentWidth := 0
	index := start
	for index < len(text) {
		graphemeFinish := text_input.unicode_next_grapheme_offset(text, index)
		graphemeWidth := text_input.unicode_grapheme_width_at(text, index)
		if graphemeFinish <= index {
			break
		}

		if currentWidth + graphemeWidth > width {
			if is_wrap_space(text[index]) {
				finish = index
				next = skip_wrap_spaces(text, graphemeFinish)
				return
			}
			if break_index > start {
				finish = break_index
				next = break_next
				return
			}
			if index == start {
				finish = graphemeFinish
				next = graphemeFinish
				return
			}
			finish = index
			next = index
			return
		}

		if is_wrap_space(text[index]) {
			break_index = index
			break_next = skip_wrap_spaces(text, graphemeFinish)
		}
		currentWidth += graphemeWidth
		index = graphemeFinish
	}

	finish = len(text)
	next = len(text)
	return
}

// input_wrapped_cursor_row_column walks the buffer text the same way
// render_input_with_cursor/render_wrapped_input_line do, returning the
// 0-based wrapped (word-wrapped) row and grapheme column the cursor sits on,
// plus the total number of wrapped rows in the buffer.
input_wrapped_cursor_row_column :: proc(
	text: string,
	cursorGraphemeIndex, width: int,
) -> (
	row, column, totalRows: int,
) {
	if width <= 0 {
		return 0, 0, 1
	}

	lineStartGrapheme := 0
	start := 0
	for index := 0; index <= len(text); index += 1 {
		if index != len(text) && text[index] != '\n' && text[index] != '\r' {
			continue
		}
		logicalLine := text[start:index]
		lineGraphemes := text_input.unicode_grapheme_count(logicalLine)
		cursorInLine := -1
		if cursorGraphemeIndex >= lineStartGrapheme &&
		   cursorGraphemeIndex <= lineStartGrapheme + lineGraphemes {
			cursorInLine = cursorGraphemeIndex - lineStartGrapheme
		}

		if len(logicalLine) == 0 {
			if cursorInLine == 0 {
				row = totalRows
				column = 0
			}
			totalRows += 1
		} else {
			wrappedStart := 0
			segmentStartGrapheme := 0
			for wrappedStart < len(logicalLine) {
				finish, next := wrapped_text_slice(logicalLine, wrappedStart, width)
				segmentGraphemes := text_input.unicode_grapheme_count(
					logicalLine[wrappedStart:finish],
				)
				nextGraphemes := text_input.unicode_grapheme_count(logicalLine[wrappedStart:next])
				if cursorInLine >= segmentStartGrapheme &&
				   cursorInLine <= segmentStartGrapheme + nextGraphemes {
					row = totalRows
					column = cursorInLine - segmentStartGrapheme
					if column > segmentGraphemes {
						column = segmentGraphemes
					}
				}
				totalRows += 1
				if next <= wrappedStart {
					break
				}
				segmentStartGrapheme += nextGraphemes
				wrappedStart = next
			}
		}

		start = index + 1
		lineStartGrapheme += lineGraphemes + 1
	}
	if totalRows == 0 {
		totalRows = 1
	}
	return
}

// input_wrapped_grapheme_index_for_row_column is the inverse of
// input_wrapped_cursor_row_column: it finds the grapheme index at the given
// wrapped row, clamping column to that row's length.
input_wrapped_grapheme_index_for_row_column :: proc(
	text: string,
	targetRow, column, width: int,
) -> int {
	if width <= 0 {
		return 0
	}

	lineStartGrapheme := 0
	start := 0
	row := 0
	for index := 0; index <= len(text); index += 1 {
		if index != len(text) && text[index] != '\n' && text[index] != '\r' {
			continue
		}
		logicalLine := text[start:index]
		lineGraphemes := text_input.unicode_grapheme_count(logicalLine)

		if len(logicalLine) == 0 {
			if row == targetRow {
				return lineStartGrapheme
			}
			row += 1
		} else {
			wrappedStart := 0
			segmentStartGrapheme := 0
			for wrappedStart < len(logicalLine) {
				finish, next := wrapped_text_slice(logicalLine, wrappedStart, width)
				segmentGraphemes := text_input.unicode_grapheme_count(
					logicalLine[wrappedStart:finish],
				)
				if row == targetRow {
					rowColumn := column
					if rowColumn > segmentGraphemes {
						rowColumn = segmentGraphemes
					}
					return lineStartGrapheme + segmentStartGrapheme + rowColumn
				}
				row += 1
				if next <= wrappedStart {
					break
				}
				segmentStartGrapheme += text_input.unicode_grapheme_count(
					logicalLine[wrappedStart:next],
				)
				wrappedStart = next
			}
		}

		start = index + 1
		lineStartGrapheme += lineGraphemes + 1
	}
	return lineStartGrapheme
}

// input_wrapped_move_cursor_vertical moves the buffer's cursor to the same
// column on the previous (direction -1) or next (direction 1) wrapped row,
// clamped to that row's length. Returns false when the cursor is already on
// the first/last wrapped row, so callers can fall back to other behavior
// (e.g. input history navigation).
input_wrapped_move_cursor_vertical :: proc(
	buffer: ^text_input.Input_Buffer,
	width, direction: int,
) -> bool {
	text := text_input.input_buffer_string(buffer)
	row, column, totalRows := input_wrapped_cursor_row_column(
		text,
		text_input.input_buffer_cursor_position(buffer),
		width,
	)
	targetRow := row + direction
	if targetRow < 0 || targetRow >= totalRows {
		return false
	}
	newIndex := input_wrapped_grapheme_index_for_row_column(text, targetRow, column, width)
	text_input.input_buffer_move_cursor_to(buffer, newIndex)
	return true
}

// input_content_width returns the wrap width used for the input panel's
// interior, shared by rendering and by cursor-movement key handling so both
// agree on where lines wrap.
input_content_width :: proc(columns: int) -> int {
	width := columns - 2
	if width < 1 {
		width = 1
	}
	return width
}

skip_wrap_spaces :: proc(text: string, start: int) -> int {
	index := start
	for index < len(text) && is_wrap_space(text[index]) {
		index += 1
	}
	return index
}

is_wrap_space :: proc(value: byte) -> bool {
	return value == ' ' || value == '\t'
}

write_clipped_line :: proc(batch: ^console.Batch, row, column, width: int, text: string) {
	if width <= 0 {
		return
	}
	finish := 0
	remaining := width
	for finish < len(text) && remaining > 0 {
		next := text_input.unicode_next_grapheme_offset(text, finish)
		graphemeWidth := text_input.unicode_grapheme_width_at(text, finish)
		if next <= finish || graphemeWidth > remaining {
			break
		}
		remaining -= graphemeWidth
		finish = next
	}
	console.batch_move_to(batch, row, column)
	console.batch_write_text(batch, text[:finish])
}
