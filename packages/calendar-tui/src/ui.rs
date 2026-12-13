use crate::backend::{self, Cache, Entry, LABELS};
use anyhow::Result;
use chrono::{DateTime, Duration, Local, NaiveDate, Timelike};
use crossterm::event::{
    self, Event, KeyCode, KeyEvent, KeyEventKind, KeyModifiers, MouseButton, MouseEventKind,
};
use ratatui::{prelude::*, widgets::*};
use serde_json::Value;
use std::{
    sync::mpsc,
    time::{Duration as Timeout, Instant},
};
const BG: Color = Color::Rgb(40, 40, 40);
const PANEL: Color = Color::Rgb(50, 48, 47);
const TODAY_BG: Color = Color::Rgb(60, 56, 54);
const TODAY_HEADER: Color = Color::Rgb(80, 73, 69);
const FG: Color = Color::Rgb(251, 241, 199);
const DIM: Color = Color::Rgb(213, 196, 161);
const LINE: Color = Color::Rgb(80, 73, 69);
const FOCUS_BG: Color = Color::Rgb(102, 92, 84);
const GOLD: Color = Color::Rgb(250, 189, 47);
const RED: Color = Color::Rgb(251, 73, 52);
const BLUE: Color = Color::Rgb(131, 165, 152);
const GREEN: Color = Color::Rgb(184, 187, 38);
const COLORS: [[u8; 3]; 7] = [
    [142, 192, 124],
    [131, 165, 152],
    [254, 128, 25],
    [211, 134, 155],
    [251, 73, 52],
    [184, 187, 38],
    [250, 189, 47],
];

fn calendar_color(cache: &Cache, id: &str) -> [u8; 3] {
    if let Some(color) = cache
        .calendars
        .iter()
        .find(|c| c.id == id)
        .and_then(|c| c.color)
    {
        return color;
    }
    let hash = id.bytes().fold(0usize, |hash, b| {
        hash.wrapping_mul(31).wrapping_add(usize::from(b))
    });
    COLORS[hash % COLORS.len()]
}
fn tint(base: [u8; 3], color: [u8; 3], percent: u16) -> Color {
    let channel = |i: usize| {
        ((u16::from(base[i]) * (100 - percent) + u16::from(color[i]) * percent) / 100) as u8
    };
    Color::Rgb(channel(0), channel(1), channel(2))
}
fn accent(color: [u8; 3]) -> Color {
    tint([235, 219, 178], color, 55)
}
fn event_background(color: [u8; 3], selected: bool) -> Color {
    let base = if selected { [67, 60, 51] } else { [43, 40, 37] };
    tint(base, color, 24)
}
fn visible(cache: &Cache, start: NaiveDate) -> Vec<&Entry> {
    let mut entries: Vec<_> = cache
        .events
        .iter()
        .filter(|e| e.overlaps(start, start + Duration::days(7)))
        .collect();
    entries.sort_by_key(|e| (e.start().ok(), e.title()));
    entries
}
fn text(frame: &mut Frame, area: Rect, value: impl Into<Text<'static>>, style: Style) {
    if area.width > 0 && area.height > 0 {
        frame.render_widget(Paragraph::new(value).style(style), area);
    }
}
fn popup_rect(area: Rect) -> Rect {
    let width = area.width.saturating_sub(4).min(100);
    let height = area.height.saturating_sub(2).min(34);
    Rect::new(
        area.x + (area.width - width) / 2,
        area.y + (area.height - height) / 2,
        width,
        height,
    )
}
struct Editor {
    entry: Entry,
    fields: [String; 5],
    field: usize,
    cursor: usize,
    review: Option<Value>,
    error: String,
    saving: bool,
    deleting: bool,
    delete_confirmation: String,
    scroll: u16,
}
impl Editor {
    fn new(entry: Entry) -> Self {
        let fields = backend::fields(&entry);
        let cursor = fields[0].len();
        Self {
            entry,
            fields,
            field: 0,
            cursor,
            review: None,
            error: String::new(),
            saving: false,
            deleting: false,
            delete_confirmation: String::new(),
            scroll: 0,
        }
    }
    fn next(&mut self, back: bool) {
        self.field = (self.field + if back { 4 } else { 1 }) % 5;
        self.cursor = self.fields[self.field].len();
    }
    fn input(&mut self, key: KeyEvent) {
        let value = &mut self.fields[self.field];
        match key.code {
            KeyCode::Tab | KeyCode::BackTab => self.next(key.code == KeyCode::BackTab),
            KeyCode::Enter if self.field == 4 => {
                value.insert(self.cursor, '\n');
                self.cursor += 1;
            }
            KeyCode::Enter => self.next(false),
            KeyCode::Char('u') if key.modifiers.contains(KeyModifiers::CONTROL) => {
                value.clear();
                self.cursor = 0;
            }
            KeyCode::Home => self.cursor = 0,
            KeyCode::End => self.cursor = value.len(),
            KeyCode::Left if self.cursor > 0 => {
                self.cursor = value[..self.cursor]
                    .char_indices()
                    .last()
                    .map(|(i, _)| i)
                    .unwrap_or(0);
            }
            KeyCode::Right if self.cursor < value.len() => {
                self.cursor += value[self.cursor..].chars().next().unwrap().len_utf8();
            }
            KeyCode::Backspace if self.cursor > 0 => {
                let previous = value[..self.cursor].char_indices().last().unwrap().0;
                value.replace_range(previous..self.cursor, "");
                self.cursor = previous;
            }
            KeyCode::Delete if self.cursor < value.len() => {
                let end = self.cursor + value[self.cursor..].chars().next().unwrap().len_utf8();
                value.replace_range(self.cursor..end, "");
            }
            KeyCode::Char(c)
                if !key
                    .modifiers
                    .intersects(KeyModifiers::CONTROL | KeyModifiers::ALT) =>
            {
                value.insert(self.cursor, c);
                self.cursor += c.len_utf8();
            }
            _ => {}
        }
    }
}
fn draw_editor(frame: &mut Frame, editor: &Editor, cache: &Cache) {
    let area = popup_rect(frame.area());
    frame.render_widget(Clear, area);
    let c = accent(calendar_color(cache, &editor.entry.calendar.id));
    let title = if editor.saving {
        if editor.deleting {
            " Deleting and verifying… "
        } else {
            " Saving and verifying… "
        }
    } else if editor.deleting {
        " Delete event · type DELETE then Enter · Esc cancel "
    } else if editor.review.is_some() {
        " Confirm · y save / PgUp/PgDn scroll / Esc return "
    } else if editor.entry.calendar.writable {
        " Edit · Ctrl+S save · Ctrl+D delete · Esc cancel "
    } else {
        " Read-only event · Esc close "
    };
    frame.render_widget(
        Block::bordered()
            .border_type(BorderType::Rounded)
            .title(title)
            .border_style(Style::default().fg(c))
            .style(Style::default().bg(PANEL).fg(FG)),
        area,
    );
    let inner = Rect::new(
        area.x + 2,
        area.y + 1,
        area.width.saturating_sub(4),
        area.height.saturating_sub(2),
    );
    let scope = if editor.entry.raw["recurringEventId"].is_string() {
        "This occurrence only"
    } else {
        "Single event"
    };
    let time = if editor.entry.all_day() {
        "Dates: YYYY-MM-DD · end date is exclusive"
    } else {
        "Times: YYYY-MM-DD h:mm AM/PM · local timezone"
    };
    text(
        frame,
        Rect::new(inner.x, inner.y, inner.width, 2),
        if editor.deleting {
            format!(
                "Account: {}\nCalendar: {}",
                backend::account_label(cache),
                editor.entry.calendar.name
            )
        } else {
            format!(
                "{} · {}\n{scope} · {time}",
                backend::account_label(cache),
                editor.entry.calendar.name
            )
        },
        Style::default().fg(DIM),
    );
    if editor.deleting {
        let f = backend::fields(&editor.entry);
        let scope = if editor.entry.raw["recurringEventId"].is_string() {
            "Only this occurrence will be deleted. The rest of the series stays."
        } else {
            "This event will be deleted from Google Calendar."
        };
        let message = format!(
            "{}\n\n{}\n→ {}\n\n{scope}\nGuest notifications: none\n\nType DELETE then Enter:\n{}▏",
            f[0], f[1], f[2], editor.delete_confirmation
        );
        frame.render_widget(
            Paragraph::new(message)
                .wrap(Wrap { trim: false })
                .style(Style::default().fg(FG)),
            Rect::new(
                inner.x,
                inner.y + 3,
                inner.width,
                inner.height.saturating_sub(5),
            ),
        );
    } else if editor.review.is_some() {
        let old = backend::fields(&editor.entry);
        let mut lines = vec![];
        for i in 0..5 {
            if old[i] != editor.fields[i] {
                lines.push(Line::styled(LABELS[i], Style::default().fg(GOLD)));
                lines.push(Line::styled(
                    format!("− {}", old[i]),
                    Style::default().fg(RED),
                ));
                lines.push(Line::styled(
                    format!("+ {}", editor.fields[i]),
                    Style::default().fg(GREEN),
                ));
                lines.push(Line::raw(""));
            }
        }
        frame.render_widget(
            Paragraph::new(lines)
                .wrap(Wrap { trim: false })
                .scroll((editor.scroll, 0)),
            Rect::new(
                inner.x,
                inner.y + 3,
                inner.width,
                inner.height.saturating_sub(5),
            ),
        );
    } else {
        let mut y = inner.y + 3;
        for (i, label) in LABELS.iter().enumerate() {
            let height = if i == 4 {
                inner.bottom().saturating_sub(y + 3).max(1)
            } else {
                2
            };
            if y >= inner.bottom().saturating_sub(2) {
                break;
            }
            let active = i == editor.field && editor.entry.calendar.writable;
            let content = if active {
                let mut v = editor.fields[i].clone();
                v.insert(editor.cursor, '▏');
                v
            } else {
                editor.fields[i].clone()
            };
            text(
                frame,
                Rect::new(inner.x, y, inner.width, 1),
                format!("{} {label}", if active { "›" } else { " " }),
                Style::default().fg(if active { GOLD } else { DIM }),
            );
            let width = usize::from(inner.width.max(1));
            let mut wrapped: Vec<Line<'static>> = Vec::new();
            for line in content.split('\n') {
                let chars: Vec<char> = line.chars().collect();
                if chars.is_empty() {
                    wrapped.push(Line::raw(""));
                }
                for part in chars.chunks(width) {
                    wrapped.push(Line::raw(part.iter().collect::<String>()));
                }
            }
            let available = height.saturating_sub(1).max(1);
            let cursor_line = if active {
                editor.fields[i][..editor.cursor]
                    .split('\n')
                    .map(|line| line.chars().count() / width + 1)
                    .sum::<usize>()
                    .saturating_sub(1)
            } else {
                0
            };
            let scroll = if active {
                cursor_line.saturating_sub(usize::from(available.saturating_sub(1))) as u16
            } else if i == 4 {
                editor.scroll
            } else {
                0
            };
            frame.render_widget(
                Paragraph::new(wrapped)
                    .scroll((scroll, 0))
                    .style(Style::default().bg(if active { BG } else { PANEL })),
                Rect::new(inner.x, y + 1, inner.width, available),
            );
            y += height + 1;
        }
    }
    let hint = if editor.error.is_empty() {
        if editor.entry.calendar.writable {
            "Tab field · Ctrl+U clear · Ctrl+S review · Ctrl+D delete · Esc cancel"
        } else {
            "PgUp/PgDn scroll description · Esc close"
        }
        .to_string()
    } else {
        editor.error.clone()
    };
    text(
        frame,
        Rect::new(inner.x, inner.bottom().saturating_sub(2), inner.width, 2),
        hint,
        Style::default().fg(if editor.error.is_empty() { DIM } else { RED }),
    );
}
// Use projected half-hour intervals so events never paint over another event in the same cell.
fn lanes(events: &[(usize, i64, i64)]) -> Vec<(usize, usize, usize)> {
    let mut rows = events.to_vec();
    rows.sort_by_key(|e| e.1);
    let mut result = vec![];
    let mut begin = 0;
    while begin < rows.len() {
        let mut end = begin + 1;
        let mut group_end = rows[begin].2;
        while end < rows.len() && rows[end].1 < group_end {
            group_end = group_end.max(rows[end].2);
            end += 1;
        }
        let mut ends: Vec<i64> = vec![];
        let mut assigned = vec![];
        for &(index, a, b) in &rows[begin..end] {
            let lane = ends.iter().position(|v| *v <= a).unwrap_or(ends.len());
            if lane == ends.len() {
                ends.push(b);
            } else {
                ends[lane] = b;
            }
            assigned.push((index, lane));
        }
        result.extend(
            assigned
                .into_iter()
                .map(|(index, lane)| (index, lane, ends.len())),
        );
        begin = end;
    }
    result
}
fn time_range(start: DateTime<Local>, end: DateTime<Local>) -> String {
    let clock = |time: DateTime<Local>| {
        time.format(if time.minute() == 0 { "%-I" } else { "%-I:%M" })
            .to_string()
    };
    if (start.hour() < 12) == (end.hour() < 12) {
        format!("{}–{} {}", clock(start), clock(end), end.format("%p"))
    } else {
        format!(
            "{} {}–{} {}",
            clock(start),
            start.format("%p"),
            clock(end),
            end.format("%p")
        )
    }
}
fn clock_label(minute: i64) -> String {
    let hour = (minute / 60) % 24;
    format!(
        "{}:{:02} {}",
        if hour % 12 == 0 { 12 } else { hour % 12 },
        minute % 60,
        if hour < 12 { "AM" } else { "PM" }
    )
}
fn all_day_rows(entries: &[&Entry], start: NaiveDate) -> u16 {
    (0..7)
        .map(|day| {
            entries
                .iter()
                .filter(|e| {
                    e.all_day()
                        && e.overlaps(start + Duration::days(day), start + Duration::days(day + 1))
                })
                .count()
        })
        .max()
        .unwrap_or(0)
        .min(2) as u16
}
fn viewport_rows(height: u16, entries: &[&Entry], start: NaiveDate) -> u16 {
    let all = all_day_rows(entries, start);
    height
        .saturating_sub(1 + all + u16::from(all > 0))
        .clamp(1, 48)
}
fn clamp_offset(offset: i64, rows: u16) -> i64 {
    offset.clamp(0, (1440 - i64::from(rows) * 30).max(0))
}
struct MouseCapture;
impl Drop for MouseCapture {
    fn drop(&mut self) {
        let _ = crossterm::execute!(std::io::stdout(), event::DisableMouseCapture);
    }
}
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
enum GridTarget {
    Event(usize),
    AllDay(NaiveDate),
}

fn draw_event(frame: &mut Frame, area: Rect, entry: &Entry, color: [u8; 3], selected: bool) {
    let style = Style::default()
        .bg(event_background(color, selected))
        .fg(FG);
    frame.render_widget(Clear, area);
    frame.render_widget(Block::default().style(style), area);
    let rail = style.fg(if selected { GOLD } else { accent(color) });
    for y in area.y..area.bottom() {
        let mark = if selected && y == area.y {
            "›"
        } else {
            "▎"
        };
        frame.buffer_mut().set_string(area.x, y, mark, rail);
    }
    if area.width == 1 {
        return;
    }
    let width = area.width - 1;
    let title_height = area.height - u16::from(area.height > 1);
    let title = if title_height == 1 {
        clipped(&entry.title(), usize::from(width))
    } else {
        entry.title()
    };
    frame.render_widget(
        Paragraph::new(title)
            .wrap(Wrap { trim: false })
            .style(style.add_modifier(if selected {
                Modifier::BOLD
            } else {
                Modifier::empty()
            })),
        Rect::new(area.x + 1, area.y, width, title_height),
    );
    if area.height > 1 {
        let range = time_range(entry.start().unwrap(), entry.end().unwrap());
        let range = if Line::raw(range.as_str()).width() > usize::from(width) {
            range.replace(" AM", "AM").replace(" PM", "PM")
        } else {
            range
        };
        text(
            frame,
            Rect::new(area.x + 1, area.bottom() - 1, width, 1),
            clipped(&range, usize::from(width)),
            style.fg(DIM),
        );
    }
}

fn draw_grid(
    frame: &mut Frame,
    area: Rect,
    entries: &[&Entry],
    cache: &Cache,
    start: NaiveDate,
    selected: usize,
    offset: i64,
) -> Vec<(Rect, GridTarget)> {
    if area.width < 40 || area.height < 8 {
        text(
            frame,
            area,
            "Enlarge the terminal to see the week grid.",
            Style::default().fg(GOLD),
        );
        return Vec::new();
    }
    let mut hits = Vec::new();
    let axis = 9;
    let usable = area.width - axis;
    let max_all = all_day_rows(entries, start);
    let grid_y = area.y + 1 + max_all + u16::from(max_all > 0);
    let rows = area.bottom().saturating_sub(grid_y).min(48);
    let offset = clamp_offset(offset, rows);
    let now = Local::now();
    for day in 0..7u16 {
        let x = area.x + axis + usable * day / 7;
        let right = area.x + axis + usable * (day + 1) / 7;
        let width = right - x;
        let date = start + Duration::days(i64::from(day));
        let today = date == now.date_naive();
        if today {
            frame.render_widget(
                Block::default().style(Style::default().bg(TODAY_BG)),
                Rect::new(x, area.y, width, area.height),
            );
        }
        text(
            frame,
            Rect::new(x, area.y, width, 1),
            format!(" {}", date.format("%a %d")),
            Style::default()
                .bg(if today { TODAY_HEADER } else { PANEL })
                .fg(if today { BLUE } else { FG })
                .add_modifier(Modifier::BOLD),
        );
        let all: Vec<_> = entries
            .iter()
            .enumerate()
            .filter(|(_, e)| e.all_day() && e.overlaps(date, date + Duration::days(1)))
            .collect();
        let overflow = all.len() > usize::from(max_all);
        let shown = usize::from(max_all) - usize::from(overflow);
        let skip = if overflow {
            all.iter()
                .position(|(index, _)| *index == selected)
                .unwrap_or(0)
        } else {
            0
        };
        for (row, (index, entry)) in all.iter().skip(skip).take(shown).enumerate() {
            let rect = Rect::new(x, area.y + 1 + row as u16, width, 1);
            draw_event(
                frame,
                rect,
                entry,
                calendar_color(cache, &entry.calendar.id),
                *index == selected,
            );
            hits.push((rect, GridTarget::Event(*index)));
        }
        if overflow {
            let rect = Rect::new(x, area.y + max_all, width, 1);
            text(
                frame,
                rect,
                format!(" +{} more", all.len() - shown),
                Style::default().fg(BLUE).bg(PANEL),
            );
            hits.push((rect, GridTarget::AllDay(date)));
        }
        for row in 0..rows {
            let minute = offset + i64::from(row) * 30;
            let line = if minute % 60 == 0 { "─" } else { "" };
            text(
                frame,
                Rect::new(x, grid_y + row, width, 1),
                format!("│{}", line.repeat(width.saturating_sub(1) as usize)),
                Style::default().fg(LINE),
            );
        }
        let intervals: Vec<_> = entries
            .iter()
            .enumerate()
            .filter(|(_, e)| !e.all_day() && e.overlaps(date, date + Duration::days(1)))
            .map(|(i, e)| {
                let (a, b) = e.minute(date);
                (i, a / 30, (b + 29) / 30)
            })
            .collect();
        for (index, lane, count) in lanes(&intervals) {
            let e = entries[index];
            let (a, b) = e.minute(date);
            let top = (a / 30 - offset / 30).max(0);
            let bottom = ((b + 29) / 30 - offset / 30).min(i64::from(rows));
            if bottom <= top {
                continue;
            }
            let span = usize::from(width);
            let left = span * lane / count;
            let right = span * (lane + 1) / count;
            if right <= left {
                continue;
            }
            let rect = Rect::new(
                x + left as u16,
                grid_y + top as u16,
                (right - left) as u16,
                (bottom - top) as u16,
            );
            draw_event(
                frame,
                rect,
                e,
                calendar_color(cache, &e.calendar.id),
                index == selected,
            );
            hits.push((rect, GridTarget::Event(index)));
        }
    }
    if max_all > 0 {
        text(
            frame,
            Rect::new(area.x, area.y + 1, axis, 1),
            "All day",
            Style::default().fg(DIM),
        );
    }
    for row in 0..rows {
        let minute = offset + i64::from(row) * 30;
        if minute >= 1440 {
            continue;
        }
        text(
            frame,
            Rect::new(area.x, grid_y + row, axis, 1),
            clock_label(minute),
            Style::default().fg(if minute % 60 == 0 { FG } else { DIM }),
        );
    }
    let day = (now.date_naive() - start).num_days();
    let minute = i64::from(now.hour() * 60 + now.minute());
    if (0..7).contains(&day) && minute >= offset && minute < offset + i64::from(rows) * 30 {
        text(
            frame,
            Rect::new(
                area.x + axis - 1,
                grid_y + ((minute - offset) / 30) as u16,
                1,
                1,
            ),
            "●",
            Style::default().fg(RED),
        );
    }
    hits
}
fn focus(entry: Option<&Entry>, start: NaiveDate, offset: &mut i64, rows: u16) {
    if let Some(e) = entry.filter(|e| !e.all_day()) {
        let date = e.start().unwrap().date_naive().max(start);
        let (minute, end) = e.minute(date);
        let window = i64::from(rows).max(1) * 30;
        if end <= *offset {
            *offset = minute / 30 * 30;
        } else if minute >= *offset + window {
            *offset = clamp_offset((minute / 30 + 2) * 30 - window, rows);
        }
    }
}
fn clipped(value: &str, width: usize) -> String {
    if Line::raw(value).width() <= width {
        return value.into();
    }
    if width == 0 {
        return String::new();
    }
    let mut result = String::new();
    let mut used = 0;
    for c in value.chars() {
        let next = Span::raw(c.to_string()).width();
        if used + next > width - 1 {
            break;
        }
        result.push(c);
        used += next;
    }
    result.push('…');
    result
}
fn body_layout(area: Rect) -> (Rect, Rect) {
    let sidebar_width = if area.width >= 120 { 16 } else { 12 }.min(area.width.saturating_sub(40));
    let body =
        Layout::horizontal([Constraint::Min(40), Constraint::Length(sidebar_width)]).split(area);
    (body[0], body[1])
}
fn calendar_sidebar(
    frame: &mut Frame,
    area: Rect,
    cache: &Cache,
    preferences: &backend::Preferences,
) {
    if area.width < 3 {
        return;
    }
    frame.render_widget(
        Block::default()
            .borders(Borders::LEFT)
            .border_style(Style::default().fg(LINE))
            .style(Style::default().bg(PANEL)),
        area,
    );
    let mut lines = vec![
        Line::styled(
            "Calendars",
            Style::default().fg(FG).add_modifier(Modifier::BOLD),
        ),
        Line::styled("c · choose", Style::default().fg(DIM)),
    ];
    for calendar in cache
        .calendars
        .iter()
        .filter(|c| preferences.enabled(&c.id))
    {
        lines.push(Line::from(vec![
            Span::styled(
                "● ",
                Style::default().fg(accent(calendar_color(cache, &calendar.id))),
            ),
            Span::raw(clipped(
                &calendar.name,
                usize::from(area.width.saturating_sub(4)),
            )),
        ]));
    }
    frame.render_widget(
        Paragraph::new(lines),
        Rect::new(area.x + 2, area.y, area.width - 2, area.height),
    );
}
fn calendar_menu(
    frame: &mut Frame,
    cache: &Cache,
    preferences: &backend::Preferences,
    state: &mut ListState,
    demo: bool,
) {
    let area = popup_rect(frame.area());
    frame.render_widget(Clear, area);
    frame.render_widget(
        Block::bordered()
            .border_type(BorderType::Rounded)
            .title(" Calendars · Space toggle · a all · n none · Esc close ")
            .style(Style::default().bg(PANEL).fg(FG))
            .border_style(Style::default().fg(BLUE)),
        area,
    );
    let inner = Rect::new(
        area.x + 2,
        area.y + 1,
        area.width.saturating_sub(4),
        area.height.saturating_sub(2),
    );
    let mut calendars: Vec<_> = cache.calendars.iter().collect();
    calendars.sort_by_key(|c| c.name.to_lowercase());
    let items: Vec<ListItem> = calendars
        .iter()
        .map(|c| {
            let enabled = preferences.enabled(&c.id);
            ListItem::new(Line::from(vec![
                Span::styled(
                    if enabled { "[x] " } else { "[ ] " },
                    Style::default().fg(if enabled {
                        accent(calendar_color(cache, &c.id))
                    } else {
                        DIM
                    }),
                ),
                Span::styled(
                    c.name.clone(),
                    Style::default().fg(if enabled { FG } else { DIM }),
                ),
                Span::styled(
                    if c.writable { "" } else { " · read-only" },
                    Style::default().fg(DIM),
                ),
            ]))
        })
        .collect();
    frame.render_stateful_widget(
        List::new(items)
            .highlight_style(Style::default().bg(FOCUS_BG).add_modifier(Modifier::BOLD))
            .highlight_symbol("› "),
        Rect::new(
            inner.x,
            inner.y,
            inner.width,
            inner.height.saturating_sub(2),
        ),
        state,
    );
    text(
        frame,
        Rect::new(inner.x, inner.bottom().saturating_sub(2), inner.width, 2),
        if demo {
            "Demo visibility changes are temporary."
        } else {
            "Saved automatically on this laptop. Hidden calendars stay cached and synced."
        },
        Style::default().fg(DIM),
    );
}
fn filtered<'a>(
    cache: &'a Cache,
    start: NaiveDate,
    preferences: &backend::Preferences,
) -> Vec<&'a Entry> {
    visible(cache, start)
        .into_iter()
        .filter(|entry| preferences.enabled(&entry.calendar.id))
        .collect()
}

#[derive(Default)]
struct Selection {
    index: Option<usize>,
    key: Option<(String, String)>,
}

impl Selection {
    fn select(&mut self, entries: &[&Entry], index: usize) {
        self.index = (index < entries.len()).then_some(index);
        self.key = entries.get(index).and_then(|entry| {
            let id = entry.raw["id"].as_str()?;
            Some((entry.calendar.id.clone(), id.into()))
        });
    }

    fn reconcile(&mut self, entries: &[&Entry]) {
        let Some(previous) = self.index else {
            return;
        };
        if let Some((calendar, id)) = &self.key {
            if let Some(index) = entries.iter().position(|entry| {
                entry.calendar.id == *calendar && entry.raw["id"].as_str() == Some(id.as_str())
            }) {
                self.index = Some(index);
                return;
            }
        }
        self.select(entries, previous.min(entries.len().saturating_sub(1)));
    }
}

fn event_at_or_after_now(entries: &[&Entry], now: DateTime<Local>) -> Option<usize> {
    entries.iter().position(|entry| {
        !entry.all_day()
            && entry
                .start()
                .is_ok_and(|start| start.date_naive() <= now.date_naive())
            && entry.end().is_ok_and(|end| end > now)
    })
}

struct Agenda {
    all_day: Option<NaiveDate>,
    state: ListState,
}

impl Agenda {
    fn new(all_day: Option<NaiveDate>, entries: &[&Entry], selected: usize) -> Self {
        let mut agenda = Self {
            all_day,
            state: ListState::default(),
        };
        let indices = agenda.indices(entries);
        agenda.state.select(
            indices
                .iter()
                .position(|&i| i == selected)
                .or((!indices.is_empty()).then_some(0)),
        );
        agenda
    }

    fn indices(&self, entries: &[&Entry]) -> Vec<usize> {
        entries
            .iter()
            .enumerate()
            .filter_map(|(i, entry)| {
                self.all_day
                    .is_none_or(|date| {
                        entry.all_day() && entry.overlaps(date, date + Duration::days(1))
                    })
                    .then_some(i)
            })
            .collect()
    }

    fn draw(
        &mut self,
        frame: &mut Frame,
        cache: &Cache,
        entries: &[&Entry],
        indices: &[usize],
    ) -> Rect {
        let popup = popup_rect(frame.area());
        frame.render_widget(Clear, popup);
        let title = self.all_day.map_or_else(
            || " Week agenda ".to_string(),
            |date| format!(" All day · {} ", date.format("%a %b %-d")),
        );
        let block = Block::bordered()
            .border_type(BorderType::Rounded)
            .title(title)
            .title_bottom(" ↑/↓ select · Enter or click open · Esc close ")
            .style(Style::default().bg(PANEL).fg(FG))
            .border_style(Style::default().fg(BLUE));
        let area = block.inner(popup);
        frame.render_widget(block, popup);
        let items = indices.iter().map(|&i| {
            let entry = entries[i];
            let color = accent(calendar_color(cache, &entry.calendar.id));
            let time = entry_label(entry);
            ListItem::new(Line::from(vec![
                Span::styled("● ", Style::default().fg(color)),
                Span::styled(format!("{time:>24}  "), Style::default().fg(DIM)),
                Span::raw(entry.title().replace(['\n', '\r'], " ")),
            ]))
        });
        if indices.is_empty() {
            text(frame, area, " No events", Style::default().fg(DIM));
        } else {
            self.state.select(Some(
                self.state.selected().unwrap_or(0).min(indices.len() - 1),
            ));
            frame.render_stateful_widget(
                List::new(items)
                    .highlight_symbol("› ")
                    .highlight_style(Style::default().bg(FOCUS_BG).add_modifier(Modifier::BOLD)),
                area,
                &mut self.state,
            );
        }
        area
    }
}

fn entry_label(entry: &Entry) -> String {
    let start = entry.start().unwrap();
    let range = if entry.all_day() {
        "All day".to_string()
    } else {
        time_range(start, entry.end().unwrap())
    };
    format!("{} · {range}", start.format("%a %-d"))
}

fn draw_header(frame: &mut Frame, area: Rect, start: NaiveDate, freshness: String) {
    text(
        frame,
        area,
        Line::from(vec![
            Span::styled(
                " Calendar  ",
                Style::default().fg(BLUE).add_modifier(Modifier::BOLD),
            ),
            Span::raw(format!(
                "{} – {}  ",
                start.format("%b %d"),
                (start + Duration::days(6)).format("%b %d, %Y")
            )),
            Span::styled(freshness, Style::default().fg(DIM)),
        ]),
        Style::default().bg(PANEL).fg(FG),
    );
}

fn draw_footer(frame: &mut Frame, area: Rect, entry: Option<&Entry>, message: &str) {
    let selection = if !message.is_empty() {
        Line::styled(format!(" {message}"), Style::default().fg(GOLD))
    } else if let Some(entry) = entry {
        Line::from(vec![
            Span::styled(" › ", Style::default().fg(GOLD)),
            Span::styled(
                format!("{}  ", entry_label(entry)),
                Style::default().fg(DIM),
            ),
            Span::styled(
                entry.title(),
                Style::default().fg(FG).add_modifier(Modifier::BOLD),
            ),
            Span::styled(
                format!("  ·  {}", entry.calendar.name),
                Style::default().fg(DIM),
            ),
        ])
    } else {
        Line::styled(" ↓ select an event", Style::default().fg(DIM))
    };
    let mut controls = vec![Span::raw(" ")];
    for (key, action) in [
        ("Click", " select  "),
        ("Enter", " open  "),
        ("Tab", " next  "),
        ("a", " agenda  "),
        ("←/→", " week  "),
        ("c", " calendars  "),
        ("q", " quit"),
    ] {
        controls.push(Span::styled(key, Style::default().fg(BLUE)));
        controls.push(Span::styled(action, Style::default().fg(DIM)));
    }
    text(
        frame,
        area,
        vec![selection, Line::from(controls)],
        Style::default().bg(PANEL),
    );
}

pub fn app(terminal: &mut ratatui::DefaultTerminal, demo: bool) -> Result<()> {
    crossterm::execute!(std::io::stdout(), event::EnableMouseCapture)?;
    let _mouse = MouseCapture;
    let cache_path = if demo {
        None
    } else {
        Some(backend::cache_dir()?.join("events.json"))
    };
    let cache_stamp = || {
        cache_path
            .as_ref()
            .and_then(|path| std::fs::metadata(path).ok()?.modified().ok())
    };
    let mut stamp = cache_stamp();
    let mut cache = if demo {
        backend::demo_cache()
    } else {
        backend::read_cache().unwrap_or_default()
    };
    let mut start = backend::week(Local::now().date_naive());
    let mut selection = Selection::default();
    let mut last_click: Option<(Rect, Instant)> = None;
    let mut offset = 7 * 60;
    let (tx, rx) = mpsc::channel::<(&'static str, Result<Cache>)>();
    let sync_tx = tx.clone();
    if !demo {
        std::thread::spawn(move || {
            let _ = sync_tx.send(("synced", backend::sync(false)));
        });
    }
    let mut syncing = !demo;
    let mut editor: Option<Editor> = None;
    let mut preferences = if demo {
        backend::Preferences::default()
    } else {
        backend::read_preferences()?
    };
    let mut menu: Option<ListState> = None;
    let mut agenda: Option<Agenda> = None;
    let mut status = String::new();
    let cache_check_interval = Timeout::from_secs(60);
    let sync_interval = Timeout::from_secs(300);
    let mut next_cache_check = Instant::now() + cache_check_interval;
    let mut last_sync = Instant::now();
    loop {
        while let Ok((operation, result)) = rx.try_recv() {
            syncing = false;
            match result {
                Ok(new) => {
                    cache = new;
                    last_click = None;
                    status = if operation != "synced" {
                        format!("Event {operation} and verified on Google Calendar")
                    } else {
                        String::new()
                    };
                    if operation != "synced" {
                        editor = None;
                    }
                }
                Err(e) => {
                    status = format!("{e:#}");
                    if let Some(editor) = editor.as_mut() {
                        editor.saving = false;
                        editor.deleting = false;
                        editor.delete_confirmation.clear();
                        editor.review = None;
                        editor.error = status.clone();
                    }
                }
            }
        }
        let now = Instant::now();
        if !demo && now >= next_cache_check {
            next_cache_check = now + cache_check_interval;
            let new_stamp = cache_stamp();
            if new_stamp != stamp {
                if let Ok(new) = backend::read_cache() {
                    cache = new;
                    stamp = new_stamp;
                    last_click = None;
                }
            }
        }
        if !demo
            && !syncing
            && !editor.as_ref().is_some_and(|edit| edit.saving)
            && last_sync.elapsed() >= sync_interval
        {
            let tx = tx.clone();
            std::thread::spawn(move || {
                let _ = tx.send(("synced", backend::sync(false)));
            });
            syncing = true;
            last_sync = Instant::now();
        }
        let now = Local::now();
        // The grid clock moves in half-hour cells. The live cache ages change once a minute.
        let seconds = if demo {
            1800 - (now.minute() % 30) * 60 - now.second()
        } else {
            let timestamp = now.timestamp();
            let week_age = (timestamp - cache.last_week).max(0);
            let full_age = (timestamp - cache.last_full).max(0);
            (60 - week_age % 60)
                .min(60 - full_age % 60)
                .min(i64::from(60 - now.second())) as u32
        };
        let redraw_at = Instant::now() + Timeout::from_secs(u64::from(seconds))
            - Timeout::from_nanos(u64::from(now.nanosecond()));
        let entries = filtered(&cache, start, &preferences);
        selection.reconcile(&entries);
        let selected = selection.index.unwrap_or(entries.len());
        let rows = viewport_rows(terminal.size()?.height.saturating_sub(3), &entries, start);
        offset = clamp_offset(offset, rows);
        let agenda_indices = agenda.as_ref().map(|agenda| agenda.indices(&entries));
        let mut agenda_area = Rect::default();
        let mut grid_hits = Vec::new();
        terminal.draw(|frame| {
            frame.render_widget(
                Block::default().style(Style::default().bg(BG).fg(FG)),
                frame.area(),
            );
            let chunks = Layout::vertical([
                Constraint::Length(1),
                Constraint::Min(8),
                Constraint::Length(2),
            ])
            .split(frame.area());
            let freshness = if demo {
                "demo · read-only".into()
            } else if syncing {
                "syncing…".into()
            } else if cache.last_week == 0 {
                "waiting for first sync".into()
            } else {
                format!(
                    "week {}m · full {}m",
                    (chrono::Utc::now().timestamp() - cache.last_week).max(0) / 60,
                    (chrono::Utc::now().timestamp() - cache.last_full).max(0) / 60
                )
            };
            draw_header(frame, chunks[0], start, freshness);
            let (grid, sidebar) = body_layout(chunks[1]);
            grid_hits = draw_grid(frame, grid, &entries, &cache, start, selected, offset);
            calendar_sidebar(frame, sidebar, &cache, &preferences);
            let message = if status.is_empty() {
                &cache.error
            } else {
                &status
            };
            draw_footer(frame, chunks[2], entries.get(selected).copied(), message);
            if let Some(editor) = &editor {
                draw_editor(frame, editor, &cache);
            }
            if let Some(menu) = menu.as_mut() {
                calendar_menu(frame, &cache, &preferences, menu, demo);
            }
            if let (Some(agenda), Some(indices)) = (agenda.as_mut(), agenda_indices.as_deref()) {
                agenda_area = agenda.draw(frame, &cache, &entries, indices);
            }
        })?;
        let now = Instant::now();
        let mut wait = redraw_at.saturating_duration_since(now);
        if !demo {
            wait = wait.min(next_cache_check.saturating_duration_since(now));
            if syncing || editor.as_ref().is_some_and(|edit| edit.saving) {
                // Worker results arrive on a separate channel from terminal events.
                wait = wait.min(Timeout::from_millis(100));
            } else {
                wait = wait.min((last_sync + sync_interval).saturating_duration_since(now));
            }
        }
        if !event::poll(wait)? {
            continue;
        }
        let input = event::read()?;
        if let (Some(picker), Some(indices)) = (agenda.as_mut(), agenda_indices.as_deref()) {
            let current = picker.state.selected().unwrap_or(0);
            let open = match input {
                Event::Key(key) if key.kind == KeyEventKind::Press => match key.code {
                    KeyCode::Esc | KeyCode::Char('a') => {
                        agenda = None;
                        continue;
                    }
                    KeyCode::Down | KeyCode::Char('j') | KeyCode::Tab => {
                        picker
                            .state
                            .select(Some((current + 1).min(indices.len().saturating_sub(1))));
                        None
                    }
                    KeyCode::Up | KeyCode::Char('k') | KeyCode::BackTab => {
                        picker.state.select(Some(current.saturating_sub(1)));
                        None
                    }
                    KeyCode::Enter => indices.get(current),
                    _ => None,
                },
                Event::Mouse(mouse) => match mouse.kind {
                    MouseEventKind::Down(MouseButton::Left)
                        if agenda_area.contains(Position::new(mouse.column, mouse.row)) =>
                    {
                        let row = picker.state.offset() + usize::from(mouse.row - agenda_area.y);
                        indices.get(row)
                    }
                    MouseEventKind::ScrollUp => {
                        picker.state.select(Some(current.saturating_sub(3)));
                        None
                    }
                    MouseEventKind::ScrollDown => {
                        picker
                            .state
                            .select(Some((current + 3).min(indices.len().saturating_sub(1))));
                        None
                    }
                    _ => None,
                },
                _ => None,
            };
            if let Some(&index) = open {
                selection.select(&entries, index);
                focus(Some(entries[index]), start, &mut offset, rows);
                editor = Some(Editor::new(entries[index].clone()));
                agenda = None;
            }
            continue;
        }
        let key = match input {
            Event::Key(key) if key.kind == KeyEventKind::Press => {
                last_click = None;
                key
            }
            Event::Mouse(mouse)
                if matches!(
                    mouse.kind,
                    MouseEventKind::ScrollUp | MouseEventKind::ScrollDown
                ) =>
            {
                last_click = None;
                let delta = if mouse.kind == MouseEventKind::ScrollUp {
                    -30
                } else {
                    30
                };
                if let Some(menu) = menu.as_mut() {
                    let current = menu.selected().unwrap_or(0);
                    menu.select(Some(if delta < 0 {
                        current.saturating_sub(1)
                    } else {
                        (current + 1).min(cache.calendars.len().saturating_sub(1))
                    }));
                } else if let Some(editor) = editor.as_mut() {
                    if delta < 0 {
                        editor.scroll = editor.scroll.saturating_sub(2);
                    } else {
                        editor.scroll = editor.scroll.saturating_add(2);
                    }
                } else {
                    offset += delta;
                }
                continue;
            }
            Event::Mouse(mouse)
                if mouse.kind == MouseEventKind::Down(MouseButton::Left)
                    && editor.is_none()
                    && menu.is_none() =>
            {
                let position = Position::new(mouse.column, mouse.row);
                match grid_hits.iter().find(|(area, _)| area.contains(position)) {
                    Some((area, GridTarget::Event(index))) => {
                        let open = *index == selected
                            && last_click.is_some_and(|(previous, when)| {
                                previous == *area && when.elapsed() <= Timeout::from_millis(450)
                            });
                        selection.select(&entries, *index);
                        if open {
                            editor = Some(Editor::new(entries[*index].clone()));
                            last_click = None;
                        } else {
                            last_click = Some((*area, Instant::now()));
                        }
                    }
                    Some((_, GridTarget::AllDay(date))) => {
                        agenda = Some(Agenda::new(Some(*date), &entries, selected));
                        last_click = None;
                    }
                    None => last_click = None,
                }
                continue;
            }
            Event::Resize(..) => {
                last_click = None;
                continue;
            }
            _ => continue,
        };
        if let Some(state) = menu.as_mut() {
            let mut calendars: Vec<_> = cache.calendars.iter().collect();
            calendars.sort_by_key(|c| c.name.to_lowercase());
            let mut updated = preferences.clone();
            let mut changed = false;
            match key.code {
                KeyCode::Esc | KeyCode::Char('c') => {
                    menu = None;
                    continue;
                }
                KeyCode::Down | KeyCode::Char('j') => state.select(Some(
                    (state.selected().unwrap_or(0) + 1).min(calendars.len().saturating_sub(1)),
                )),
                KeyCode::Up | KeyCode::Char('k') => {
                    state.select(Some(state.selected().unwrap_or(0).saturating_sub(1)))
                }
                KeyCode::Char(' ') | KeyCode::Enter => {
                    if let Some(c) = state.selected().and_then(|i| calendars.get(i)) {
                        updated.toggle(&c.id);
                        changed = true;
                    }
                }
                KeyCode::Char('a') => {
                    updated.hidden_calendars.clear();
                    changed = true;
                }
                KeyCode::Char('n') => {
                    updated
                        .hidden_calendars
                        .extend(calendars.iter().map(|c| c.id.clone()));
                    changed = true;
                }
                _ => {}
            }
            if changed {
                if demo {
                    preferences = updated;
                    selection = Selection::default();
                    continue;
                }
                match backend::write_preferences(&updated) {
                    Ok(()) => {
                        preferences = updated;
                        selection = Selection::default();
                        status.clear();
                    }
                    Err(e) => status = format!("Could not save calendar selection: {e:#}"),
                }
            }
            continue;
        }
        if let Some(edit) = editor.as_mut() {
            if edit.saving {
                continue;
            }
            if edit.deleting {
                match key.code {
                    KeyCode::Esc => {
                        edit.deleting = false;
                        edit.delete_confirmation.clear();
                    }
                    KeyCode::Backspace => {
                        edit.delete_confirmation.pop();
                    }
                    KeyCode::Char(c)
                        if !key
                            .modifiers
                            .intersects(KeyModifiers::CONTROL | KeyModifiers::ALT)
                            && edit.delete_confirmation.len() < 6 =>
                    {
                        edit.delete_confirmation.push(c);
                    }
                    KeyCode::Enter if edit.delete_confirmation == "DELETE" => {
                        let entry = edit.entry.clone();
                        let tx = tx.clone();
                        edit.saving = true;
                        std::thread::spawn(move || {
                            let _ = tx.send(("deleted", backend::delete(entry)));
                        });
                    }
                    _ => {}
                }
                continue;
            }
            if edit.review.is_some() {
                if key.code == KeyCode::PageDown {
                    edit.scroll = edit.scroll.saturating_add(5);
                    continue;
                }
                if key.code == KeyCode::PageUp {
                    edit.scroll = edit.scroll.saturating_sub(5);
                    continue;
                }
                if key.code == KeyCode::Esc {
                    edit.review = None;
                    continue;
                }
                if key.code == KeyCode::Char('y') {
                    let entry = edit.entry.clone();
                    let patch = edit.review.clone().unwrap();
                    let tx = tx.clone();
                    edit.saving = true;
                    std::thread::spawn(move || {
                        let _ = tx.send(("saved", backend::save(entry, patch)));
                    });
                }
                continue;
            }
            if key.code == KeyCode::Esc {
                editor = None;
                continue;
            }
            if !edit.entry.calendar.writable {
                match key.code {
                    KeyCode::PageDown => edit.scroll = edit.scroll.saturating_add(3),
                    KeyCode::PageUp => edit.scroll = edit.scroll.saturating_sub(3),
                    _ => {}
                }
                continue;
            }
            if key.code == KeyCode::Char('d') && key.modifiers.contains(KeyModifiers::CONTROL) {
                match backend::validate_delete(&edit.entry) {
                    Ok(()) => {
                        edit.deleting = true;
                        edit.delete_confirmation.clear();
                        edit.error.clear();
                    }
                    Err(e) => edit.error = e.to_string(),
                }
                continue;
            }
            if key.code == KeyCode::Char('s') && key.modifiers.contains(KeyModifiers::CONTROL) {
                match backend::patch(&edit.entry, &edit.fields) {
                    Ok(patch) if patch.as_object().is_some_and(|p| p.is_empty()) => {
                        edit.error = "No changes to save".into();
                    }
                    Ok(patch) => {
                        edit.review = Some(patch);
                        edit.scroll = 0;
                        edit.error.clear();
                    }
                    Err(e) => edit.error = format!("{e:#}"),
                }
            } else {
                edit.input(key);
            }
            continue;
        }
        let input_now = Local::now();
        match key.code {
            KeyCode::Char('c') if !key.modifiers.contains(KeyModifiers::CONTROL) => {
                menu = Some(ListState::default().with_selected(Some(0)))
            }
            KeyCode::Char('a') if key.modifiers.is_empty() => {
                agenda = Some(Agenda::new(None, &entries, selected));
            }
            KeyCode::Char('q') | KeyCode::Esc => break,
            KeyCode::Char('c') if key.modifiers.contains(KeyModifiers::CONTROL) => break,
            KeyCode::Down | KeyCode::Char('j')
                if selection.index.is_none() && start == backend::week(input_now.date_naive()) =>
            {
                let now = input_now;
                let minute = i64::from(now.hour() * 60 + now.minute()) / 30 * 30;
                let window = i64::from(rows) * 30;
                if minute < offset || minute >= offset + window {
                    offset = clamp_offset(minute - window / 2 / 30 * 30, rows);
                }
                if let Some(index) = event_at_or_after_now(&entries, now) {
                    selection.select(&entries, index);
                    focus(Some(entries[index]), now.date_naive(), &mut offset, rows);
                }
            }
            KeyCode::Down
            | KeyCode::Char('j')
            | KeyCode::Up
            | KeyCode::Char('k')
            | KeyCode::Tab
            | KeyCode::BackTab => {
                let last = entries.len().saturating_sub(1);
                let next = match key.code {
                    KeyCode::BackTab | KeyCode::Up | KeyCode::Char('k')
                        if selection.index.is_none() =>
                    {
                        last
                    }
                    _ if selection.index.is_none() => 0,
                    KeyCode::Tab if selected == last => 0,
                    KeyCode::BackTab if selected == 0 => last,
                    KeyCode::BackTab | KeyCode::Up | KeyCode::Char('k') => {
                        selected.saturating_sub(1)
                    }
                    _ => (selected + 1).min(last),
                };
                selection.select(&entries, next);
                focus(entries.get(next).copied(), start, &mut offset, rows);
            }
            KeyCode::Home => offset = 0,
            KeyCode::End => offset = 1440,
            KeyCode::PageUp => offset = (offset - 180).max(0),
            KeyCode::PageDown => offset = (offset + 180).min(1380),
            KeyCode::Left | KeyCode::Right | KeyCode::Char('t') => {
                let next = match key.code {
                    KeyCode::Left => start - Duration::days(7),
                    KeyCode::Right => start + Duration::days(7),
                    _ => backend::week(Local::now().date_naive()),
                };
                let (a, b) = backend::coverage(Local::now().date_naive());
                if next + Duration::days(7) > a && next < b {
                    start = next;
                    selection = Selection::default();
                    status.clear();
                } else {
                    status = "End of the four-month cache".into();
                }
            }
            KeyCode::Char('r') if !syncing && !demo => {
                let tx = tx.clone();
                std::thread::spawn(move || {
                    let _ = tx.send(("synced", backend::sync(true)));
                });
                syncing = true;
                last_sync = Instant::now();
            }
            KeyCode::Delete => {
                if let Some(entry) = entries.get(selected) {
                    match backend::validate_delete(entry) {
                        Ok(()) => {
                            let mut popup = Editor::new((*entry).clone());
                            popup.deleting = true;
                            editor = Some(popup);
                        }
                        Err(e) => status = e.to_string(),
                    }
                }
            }
            KeyCode::Enter => {
                if let Some(entry) = entries.get(selected) {
                    editor = Some(Editor::new((*entry).clone()));
                }
            }
            _ => {}
        }
    }
    Ok(())
}
#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn event_ranges_use_compact_us_times() {
        use chrono::TimeZone;
        let t = |hour, minute| {
            Local
                .with_ymd_and_hms(2026, 1, 15, hour, minute, 0)
                .unwrap()
        };
        assert_eq!(time_range(t(9, 0), t(10, 0)), "9–10 AM");
        assert_eq!(time_range(t(9, 30), t(10, 45)), "9:30–10:45 AM");
        assert_eq!(time_range(t(11, 30), t(13, 0)), "11:30 AM–1 PM");
        assert_eq!(
            time_range(t(23, 0), t(1, 0) + Duration::days(1)),
            "11 PM–1 AM"
        );
        assert_eq!(time_range(t(0, 0), t(1, 0)), "12–1 AM");
    }
    #[test]
    fn us_clock_formats_day_boundaries() {
        assert_eq!(clock_label(0), "12:00 AM");
        assert_eq!(clock_label(720), "12:00 PM");
        assert_eq!(clock_label(1410), "11:30 PM");
    }
    #[test]
    fn scrolling_reaches_both_ends_without_dead_steps() {
        let rows = 20;
        assert_eq!(clamp_offset(-30, rows), 0);
        let last = clamp_offset(1440, rows);
        assert_eq!(last + i64::from(rows - 1) * 30, 1410);
        assert_eq!(clamp_offset(last - 30, rows), last - 30);
    }
    #[test]
    fn overlaps_get_separate_lanes() {
        let result = lanes(&[(0, 10, 12), (1, 11, 13), (2, 13, 14)]);
        assert_eq!(result, vec![(0, 0, 2), (1, 1, 2), (2, 0, 1)]);
    }
    #[test]
    fn touching_events_share_full_width() {
        assert_eq!(
            lanes(&[(0, 10, 12), (1, 12, 14)]),
            vec![(0, 0, 1), (1, 0, 1)]
        );
    }
    #[test]
    fn connected_overlap_group_uses_peak_lanes() {
        let result = lanes(&[(0, 10, 20), (1, 12, 14), (2, 14, 16)]);
        assert_eq!(result, vec![(0, 0, 2), (1, 1, 2), (2, 1, 2)]);
    }
    #[test]
    fn editor_handles_unicode() {
        let e = Entry {
            calendar: backend::Calendar {
                id: "x".into(),
                name: "x".into(),
                writable: true,
                color: None,
            },
            raw: serde_json::json!({"summary":"é"}),
        };
        let mut editor = Editor::new(e);
        editor.input(KeyEvent::new(KeyCode::Backspace, KeyModifiers::NONE));
        assert_eq!(editor.fields[0], "");
    }
}

#[cfg(test)]
mod rendering_tests {
    use super::*;
    use ratatui::backend::TestBackend;
    fn fixture() -> (Cache, NaiveDate) {
        let start = NaiveDate::from_ymd_opt(2026, 10, 26).unwrap();
        let calendar = backend::Calendar {
            id: "physics".into(),
            name: "Classes".into(),
            writable: true,
            color: None,
        };
        let a = backend::midnight(start).unwrap() + Duration::hours(9);
        let e = Entry {
            calendar: calendar.clone(),
            raw: serde_json::json!({"id":"demo","summary":"Physics","start":{"dateTime":a.to_rfc3339()},"end":{"dateTime":(a+Duration::hours(1)).to_rfc3339()}}),
        };
        (
            Cache {
                events: vec![e],
                calendars: vec![calendar],
                ..Cache::default()
            },
            start,
        )
    }
    #[test]
    fn windowed_sizes_keep_week_sidebar_and_titles_readable() {
        let (cache, start) = fixture();
        let preferences = backend::Preferences::default();
        for (width, height) in [(140, 39), (100, 28), (80, 24)] {
            let mut terminal = Terminal::new(TestBackend::new(width, height)).unwrap();
            terminal
                .draw(|frame| {
                    let area = Rect::new(0, 1, width, height - 3);
                    let (grid, sidebar) = body_layout(area);
                    assert!(sidebar.width <= 16);
                    assert_eq!(grid.right(), sidebar.x);
                    draw_grid(
                        frame,
                        grid,
                        &visible(&cache, start),
                        &cache,
                        start,
                        usize::MAX,
                        420,
                    );
                    calendar_sidebar(frame, sidebar, &cache, &preferences);
                })
                .unwrap();
            let buffer = terminal.backend().buffer();
            let content = buffer
                .content
                .iter()
                .map(|c| c.symbol())
                .collect::<String>();
            assert!(
                content.contains("Physics"),
                "Event title must remain visible at {width}x{height}"
            );
            assert!(content.contains("Sun 01"));
            assert!(content.contains("Calendars"));
        }
    }
    #[test]
    fn disabled_calendar_is_hidden_without_removing_cache() {
        let (cache, start) = fixture();
        let mut preferences = backend::Preferences::default();
        assert_eq!(filtered(&cache, start, &preferences).len(), 1);
        preferences.toggle("physics");
        assert!(filtered(&cache, start, &preferences).is_empty());
        assert_eq!(cache.events.len(), 1);
        preferences.toggle("physics");
        assert_eq!(filtered(&cache, start, &preferences).len(), 1);
    }
    #[test]
    fn grid_renders_time_axis_and_calendar_color() {
        let (cache, start) = fixture();
        let mut terminal = Terminal::new(TestBackend::new(140, 38)).unwrap();
        terminal
            .draw(|frame| {
                draw_grid(
                    frame,
                    frame.area(),
                    &visible(&cache, start),
                    &cache,
                    start,
                    0,
                    420,
                );
            })
            .unwrap();
        let buffer = terminal.backend().buffer();
        let content = buffer
            .content
            .iter()
            .map(|c| c.symbol())
            .collect::<String>();
        assert!(content.contains("9–10 AM"));
        assert!(content.contains("Physics"));
        assert!(content.contains("Mon 26"));
        assert!(buffer
            .content
            .iter()
            .any(|cell| cell.bg == event_background(calendar_color(&cache, "physics"), true)));
        assert!(buffer
            .content
            .iter()
            .any(|cell| cell.symbol() == "›" && cell.fg == GOLD));
    }
    #[test]
    fn timed_click_rects_match_scrolled_overlapping_blocks() {
        let (mut cache, start) = fixture();
        let mut other = cache.events[0].clone();
        other.raw["id"] = "other".into();
        other.raw["summary"] = "Other".into();
        cache.events.push(other);
        let entries = visible(&cache, start);
        let mut terminal = Terminal::new(TestBackend::new(80, 24)).unwrap();
        let mut hits = Vec::new();
        terminal
            .draw(|frame| {
                hits = draw_grid(frame, frame.area(), &entries, &cache, start, 1, 570);
            })
            .unwrap();
        assert_eq!(
            hits,
            [
                (Rect::new(9, 1, 5, 1), GridTarget::Event(0)),
                (Rect::new(14, 1, 5, 1), GridTarget::Event(1)),
            ]
        );
        let buffer = terminal.backend().buffer();
        assert_eq!(buffer[(9, 1)].symbol(), "▎");
        assert_eq!(buffer[(14, 1)].symbol(), "›");
    }

    #[test]
    fn first_down_skips_past_events_and_other_days() {
        let (mut cache, start) = fixture();
        let monday = cache.events[0].start().unwrap();
        let tuesday = monday + Duration::days(1);
        let timed = |at: DateTime<Local>| {
            let mut entry = cache.events[0].clone();
            entry.raw["start"]["dateTime"] = at.to_rfc3339().into();
            entry.raw["end"]["dateTime"] = (at + Duration::hours(1)).to_rfc3339().into();
            entry
        };
        cache.events.extend([
            timed(tuesday),
            timed(tuesday + Duration::hours(2)),
            timed(tuesday + Duration::days(1)),
        ]);
        let entries = visible(&cache, start);
        assert_eq!(
            event_at_or_after_now(&entries, tuesday - Duration::hours(1)),
            Some(1)
        );
        assert_eq!(
            event_at_or_after_now(&entries, tuesday + Duration::minutes(30)),
            Some(1)
        );
        assert_eq!(
            event_at_or_after_now(&entries, tuesday + Duration::hours(1)),
            Some(2)
        );
        assert_eq!(
            event_at_or_after_now(&entries, tuesday + Duration::hours(3)),
            None
        );
    }

    #[test]
    fn selection_follows_the_event_if_a_sync_inserts_an_earlier_row() {
        let (mut cache, start) = fixture();
        let mut selection = Selection::default();
        selection.select(&visible(&cache, start), 0);
        let mut incoming = cache.events[0].clone();
        incoming.raw["id"] = "other".into();
        incoming.raw["summary"] = "Earlier in order".into();
        cache.events.push(incoming);
        let entries = visible(&cache, start);
        selection.reconcile(&entries);
        assert_eq!(selection.index, Some(1));
        assert_eq!(entries[1].raw["id"], "demo");
    }

    #[test]
    fn selected_all_day_event_remains_visible() {
        let (mut cache, start) = fixture();
        let calendar = cache.calendars[0].clone();
        cache.events=(0..6).map(|i|Entry{calendar:calendar.clone(),raw:serde_json::json!({"id":i.to_string(),"summary":format!("All day {i}"),"start":{"date":start.to_string()},"end":{"date":(start+Duration::days(1)).to_string()}})}).collect();
        let mut terminal = Terminal::new(TestBackend::new(140, 38)).unwrap();
        let mut hits = Vec::new();
        let entries = visible(&cache, start);
        terminal
            .draw(|frame| {
                hits = draw_grid(frame, frame.area(), &entries, &cache, start, 5, 420);
            })
            .unwrap();
        let content = terminal
            .backend()
            .buffer()
            .content
            .iter()
            .map(|c| c.symbol())
            .collect::<String>();
        assert!(content.contains("All day 5"));
        assert!(content.contains("+5 more"));
        assert!(hits
            .iter()
            .any(|(area, target)| area.y == 1 && *target == GridTarget::Event(5)));
        assert!(hits
            .iter()
            .any(|(area, target)| area.y == 2 && *target == GridTarget::AllDay(start)));
        assert_eq!(
            Agenda::new(Some(start), &entries, 5).indices(&entries),
            [0, 1, 2, 3, 4, 5]
        );
    }
}

#[cfg(test)]
mod demo_preview {
    use super::*;
    use ratatui::backend::TestBackend;
    #[test]
    fn render_readonly_demo() {
        let cache = backend::demo_cache();
        assert!(!cache.events.is_empty());
        assert!(cache.calendars.iter().all(|c| !c.writable));
        let start = backend::week(Local::now().date_naive());
        let entries = visible(&cache, start);
        let mut terminal = Terminal::new(TestBackend::new(140, 39)).unwrap();
        terminal
            .draw(|frame| {
                frame.render_widget(
                    Block::default().style(Style::default().bg(BG).fg(FG)),
                    frame.area(),
                );
                draw_header(
                    frame,
                    Rect::new(0, 0, 140, 1),
                    start,
                    "demo · read-only".into(),
                );
                let (grid, sidebar) = body_layout(Rect::new(0, 1, 140, 36));
                let selected = 1;
                draw_grid(frame, grid, &entries, &cache, start, selected, 420);
                calendar_sidebar(frame, sidebar, &cache, &backend::Preferences::default());
                draw_footer(
                    frame,
                    Rect::new(0, 37, 140, 2),
                    entries.get(selected).copied(),
                    "",
                );
            })
            .unwrap();
        let Some(path) = std::env::var_os("CALENDAR_TUI_RENDER_DOCS") else {
            return;
        };
        fn hex(c: Color, default: Color) -> String {
            match c {
                Color::Rgb(r, g, b) => format!("#{r:02x}{g:02x}{b:02x}"),
                Color::White => "#ffffff".into(),
                _ => match default {
                    Color::Rgb(r, g, b) => format!("#{r:02x}{g:02x}{b:02x}"),
                    _ => "#282828".into(),
                },
            }
        }
        fn escape(s: &str) -> String {
            s.replace('&', "&amp;")
                .replace('<', "&lt;")
                .replace('>', "&gt;")
        }
        let buffer = terminal.backend().buffer();
        let mut svg = format!("<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"1260\" height=\"702\" viewBox=\"0 0 1260 702\"><title>Calendar TUI demo with fictional events</title><rect width=\"1260\" height=\"702\" fill=\"{}\"/><g font-family=\"DejaVu Sans Mono,monospace\" font-size=\"14\" xml:space=\"preserve\">", hex(BG, BG));
        for y in 0..39u16 {
            let mut x = 0;
            while x < 140 {
                let cell = &buffer[(x, y)];
                let mut end = x + 1;
                while end < 140
                    && buffer[(end, y)].bg == cell.bg
                    && buffer[(end, y)].fg == cell.fg
                    && buffer[(end, y)].modifier == cell.modifier
                {
                    end += 1;
                }
                let value = (x..end)
                    .map(|i| buffer[(i, y)].symbol())
                    .collect::<String>();
                svg.push_str(&format!(
                    "<rect x=\"{}\" y=\"{}\" width=\"{}\" height=\"18\" fill=\"{}\"/>",
                    x * 9,
                    y * 18,
                    (end - x) * 9,
                    hex(cell.bg, BG)
                ));
                if !value.trim().is_empty() {
                    svg.push_str(&format!(
                        "<text x=\"{}\" y=\"{}\" fill=\"{}\"{}>{}</text>",
                        x * 9,
                        y * 18 + 14,
                        hex(cell.fg, FG),
                        if cell.modifier.contains(Modifier::BOLD) {
                            " font-weight=\"bold\""
                        } else {
                            ""
                        },
                        escape(&value)
                    ));
                }
                x = end;
            }
        }
        svg.push_str("</g></svg>");
        std::fs::write(path, svg).unwrap();
    }
}
