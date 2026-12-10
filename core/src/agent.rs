//! What agents use: the `openboard` command and its MCP server (`openboard mcp`) both call `call`
//! with a tool name and JSON arguments, and get JSON back. Everything goes through `ProjectStore`, so
//! agents follow the same rules as the app and every edit lands in the task's history.
//!
//! Agents name things the way people see them: projects by key (`WEB`), tasks by id (`WEB-12`), lanes
//! by name or status ("In Progress", "doing"), labels and modules by name.

use std::sync::Arc;

use serde_json::{Map, Value, json};

use crate::dates;
use crate::error::CoreError;
use crate::model::{Lane, Module, Priority, Project, TaskItem, TaskKind, TaskLabel, TaskStatus};
use crate::store::ProjectStore;

const AGENTS_MD: &str = include_str!("../../AGENTS.md");
/// Where the guide ends in `AGENTS.md`; what follows is for people and agents changing OpenBoard's code.
const GUIDE_END: &str = "<!-- The app's built-in guide";

/// The guide for agents, shown by `openboard help` and sent to MCP clients when they connect: the
/// first part of `AGENTS.md`, up to its marker line.
pub fn guide() -> &'static str {
    AGENTS_MD.split(GUIDE_END).next().unwrap_or(AGENTS_MD).trim_end()
}

/// One tool: its name, what it does, and its JSON Schema, for `tools/list`.
pub struct Tool {
    pub name: &'static str,
    pub description: &'static str,
    pub schema: fn() -> Value,
}

/// The tools MCP clients see. Deleting is left out on purpose: agents archive, which the user can undo
/// in the app. The command has `delete` and `delete-label` with `--yes`.
pub const TOOLS: &[Tool] = &[
    Tool {
        name: "list_projects",
        description: "List the projects with their keys (WEB in WEB-12), task counts, lanes, labels, and modules.",
        schema: || json!({ "type": "object", "properties": {} }),
    },
    Tool {
        name: "list_tasks",
        description: "List a project's work items, optionally only one status or lane, label, or module, or a date range. Done items are left out unless include_done is true or a completed_ filter is given. Days are YYYY-MM-DD, today, yesterday, tomorrow, or an offset like -7d or +2w; ranges include both ends. Ask for what you need (updated_from: -1d, limit) instead of reading everything.",
        schema: || {
            let day = |what: &str| json!({ "type": "string", "description": what });
            json!({
                "type": "object",
                "properties": {
                    "project": { "type": "string", "description": "Project key, like WEB" },
                    "status": { "type": "string", "description": "Lane name or status: backlog, todo, doing, done" },
                    "label": { "type": "string" },
                    "module": { "type": "string" },
                    "include_done": { "type": "boolean" },
                    "archived": { "type": "boolean", "description": "List the archived work items instead" },
                    "due_from": day("Due on or after this day"),
                    "due_to": day("Due on or before this day (due_to: yesterday finds overdue items)"),
                    "no_due": { "type": "boolean", "description": "Only items without a due date" },
                    "created_from": day("Created on or after this day"),
                    "created_to": day("Created on or before this day"),
                    "updated_from": day("Changed on or after this day (any edit, move, or label change)"),
                    "updated_to": day("Changed on or before this day"),
                    "completed_from": day("Finished on or after this day"),
                    "completed_to": day("Finished on or before this day"),
                    "sort": {
                        "type": "string",
                        "enum": SORTS,
                        "description": "board (lane by lane, the default), newest or oldest created, updated (latest change first), due (soonest first), priority (urgent first)"
                    },
                    "limit": { "type": "integer", "description": "At most this many items" }
                },
                "required": ["project"]
            })
        },
    },
    Tool {
        name: "get_task",
        description: "Get one work item by id (WEB-12), with its notes and its change history. history_since keeps only the changes from that day on (YYYY-MM-DD, today, -7d…).",
        schema: || {
            json!({
                "type": "object",
                "properties": { "id": { "type": "string" }, "history_since": { "type": "string" } },
                "required": ["id"]
            })
        },
    },
    Tool {
        name: "search_tasks",
        description: "Search work items in every project. Every word must match the title, notes, id, labels, module, or project.",
        schema: || {
            json!({
                "type": "object",
                "properties": { "query": { "type": "string" }, "limit": { "type": "integer" } },
                "required": ["query"]
            })
        },
    },
    Tool {
        name: "create_task",
        description: "Create a work item. Lands in the first To Do lane unless status names another lane.",
        schema: || {
            json!({
                "type": "object",
                "properties": {
                    "project": { "type": "string", "description": "Project key, like WEB" },
                    "title": { "type": "string" },
                    "notes": { "type": "string" },
                    "status": { "type": "string", "description": "Lane name or status: backlog, todo, doing, done" },
                    "priority": { "type": "string", "enum": ["none", "low", "medium", "high", "urgent"] },
                    "type": { "type": "string", "enum": ["task", "bug", "feature", "improvement"] },
                    "due": { "type": "string", "description": "YYYY-MM-DD, with an optional time (2026-12-01 14:30); today, tomorrow, +3d work too" },
                    "labels": { "type": "array", "items": { "type": "string" } },
                    "module": { "type": "string" },
                    "top": { "type": "boolean", "description": "Put it at the top of the lane" }
                },
                "required": ["project", "title"]
            })
        },
    },
    Tool {
        name: "update_task",
        description: "Change a work item. Only the fields given change. due or module set to an empty string clears them. labels replaces all labels; add_labels and remove_labels change some. append_notes adds a paragraph to the notes.",
        schema: || {
            json!({
                "type": "object",
                "properties": {
                    "id": { "type": "string", "description": "Task id, like WEB-12" },
                    "title": { "type": "string" },
                    "notes": { "type": "string" },
                    "append_notes": { "type": "string" },
                    "status": { "type": "string", "description": "Lane name or status: backlog, todo, doing, done" },
                    "priority": { "type": "string", "enum": ["none", "low", "medium", "high", "urgent"] },
                    "type": { "type": "string", "enum": ["task", "bug", "feature", "improvement"] },
                    "due": { "type": "string", "description": "YYYY-MM-DD, with an optional time (2026-12-01 14:30); today, tomorrow, +3d work too; empty clears" },
                    "labels": { "type": "array", "items": { "type": "string" } },
                    "add_labels": { "type": "array", "items": { "type": "string" } },
                    "remove_labels": { "type": "array", "items": { "type": "string" } },
                    "module": { "type": "string", "description": "Module name, or empty to clear" }
                },
                "required": ["id"]
            })
        },
    },
    Tool {
        name: "archive_task",
        description: "Archive a work item: it leaves the board, lists, and search but is kept, with its history, until restored. Use this instead of deleting duplicates or dropped work.",
        schema: || json!({ "type": "object", "properties": { "id": { "type": "string" } }, "required": ["id"] }),
    },
    Tool {
        name: "restore_task",
        description: "Bring an archived work item back to the board, in the lane it left.",
        schema: || json!({ "type": "object", "properties": { "id": { "type": "string" } }, "required": ["id"] }),
    },
    Tool {
        name: "create_label",
        description: "Create a label in a project, to give work items with labels or add_labels. Names are unique in a project, any case. Without a color it takes the first one the project's labels don't use yet.",
        schema: || {
            json!({
                "type": "object",
                "properties": {
                    "project": { "type": "string", "description": "Project key, like WEB" },
                    "name": { "type": "string" },
                    "color": { "type": "string", "enum": LABEL_COLORS }
                },
                "required": ["project", "name"]
            })
        },
    },
    Tool {
        name: "update_label",
        description: "Rename or recolor a label. Work items keep it under its new name. Only the fields given change.",
        schema: || {
            json!({
                "type": "object",
                "properties": {
                    "project": { "type": "string", "description": "Project key, like WEB" },
                    "label": { "type": "string", "description": "The label's current name" },
                    "name": { "type": "string", "description": "Its new name" },
                    "color": { "type": "string", "enum": LABEL_COLORS }
                },
                "required": ["project", "label"]
            })
        },
    },
];

/// The label colors the app draws (`Palette` in the Swift app).
const LABEL_COLORS: [&str; 10] =
    ["indigo", "blue", "teal", "green", "yellow", "orange", "red", "pink", "purple", "gray"];

/// Runs one tool. `delete_task` and `delete_label` are here too, for the command; MCP clients don't see
/// them.
pub fn call(store: &Arc<ProjectStore>, tool: &str, args: &Value) -> Result<Value, CoreError> {
    let args = Args(args.as_object().cloned().unwrap_or_default());
    match tool {
        "list_projects" => list_projects(store),
        "list_tasks" => list_tasks(store, &args),
        "get_task" => get_task(store, &args),
        "search_tasks" => search_tasks(store, &args),
        "create_task" => create_task(store, &args),
        "update_task" => update_task(store, &args),
        "archive_task" => archive_task(store, &args),
        "restore_task" => restore_task(store, &args),
        "delete_task" => delete_task(store, &args),
        "create_label" => create_label(store, &args),
        "update_label" => update_label(store, &args),
        "delete_label" => delete_label(store, &args),
        other => Err(CoreError::invalid(format!("Unknown tool '{other}'."))),
    }
}

struct Args(Map<String, Value>);

impl Args {
    fn text(&self, key: &str) -> Option<String> {
        match self.0.get(key)? {
            Value::String(text) => Some(text.clone()),
            Value::Null => Some(String::new()),
            other => Some(other.to_string()),
        }
    }

    fn required(&self, key: &str) -> Result<String, CoreError> {
        self.text(key)
            .filter(|text| !text.trim().is_empty())
            .ok_or_else(|| CoreError::invalid(format!("'{key}' is required.")))
    }

    fn flag(&self, key: &str) -> bool {
        self.0.get(key).and_then(Value::as_bool).unwrap_or(false)
    }

    fn list(&self, key: &str) -> Option<Vec<String>> {
        match self.0.get(key)? {
            Value::Array(items) => Some(items.iter().filter_map(|item| item.as_str().map(str::to_string)).collect()),
            Value::String(text) => {
                Some(text.split(',').map(|part| part.trim().to_string()).filter(|p| !p.is_empty()).collect())
            }
            _ => None,
        }
    }
}

/// A project with what's needed to read its tasks.
struct Context {
    project: Project,
    lanes: Vec<Lane>,
    labels: Vec<TaskLabel>,
    modules: Vec<Module>,
}

impl Context {
    fn load(store: &ProjectStore, project: Project) -> Result<Self, CoreError> {
        Ok(Context {
            lanes: store.lanes(project.id.clone())?,
            labels: store.labels(project.id.clone())?,
            modules: store.modules(project.id.clone())?,
            project,
        })
    }

    fn task_json(&self, task: &TaskItem, full: bool) -> Value {
        let lane = self.lanes.iter().find(|lane| lane.id == task.lane_id);
        let mut value = json!({
            "id": format!("{}-{}", self.project.key, task.number),
            "title": task.title,
            "status": lane.map(|lane| lane.status.as_str()).unwrap_or(task.status.as_str()),
            "lane": lane.map(|lane| lane.name.as_str()).unwrap_or(""),
            "type": task.kind.as_str(),
            "priority": task.priority.as_str(),
            "due": task.due_date.as_ref().map(|_| task.due_text()),
            // In the project's label order: the store keeps no order for a task's labels.
            "labels": self.labels.iter()
                .filter(|label| task.label_ids.contains(&label.id))
                .map(|label| label.name.clone())
                .collect::<Vec<_>>(),
            "module": task.module_id.as_ref()
                .and_then(|id| self.modules.iter().find(|module| &module.id == id).map(|module| module.name.clone())),
        });
        if task.archived_at.is_some() {
            value["archived"] = json!(true);
        }
        if full {
            value["project"] = json!(self.project.name);
            value["notes"] = json!(task.notes);
            value["created_at"] = json!(task.created_at);
            value["updated_at"] = json!(task.updated_at);
            value["completed_at"] = json!(task.completed_at);
        } else if !task.notes.is_empty() {
            value["has_notes"] = json!(true);
        }
        value
    }

    /// A lane by name ("In Progress") or status word ("doing", "to do", "done").
    fn lane(&self, wanted: &str) -> Result<&Lane, CoreError> {
        let wanted = wanted.trim().to_lowercase();
        if let Some(lane) = self.lanes.iter().find(|lane| lane.name.to_lowercase() == wanted) {
            return Ok(lane);
        }
        let status = match wanted.replace(['-', '_'], " ").as_str() {
            "backlog" => Some(TaskStatus::Backlog),
            "todo" | "to do" => Some(TaskStatus::Todo),
            "doing" | "in progress" | "started" => Some(TaskStatus::Doing),
            "done" | "complete" | "completed" | "closed" => Some(TaskStatus::Done),
            _ => None,
        };
        status.and_then(|status| self.lanes.iter().find(|lane| lane.status == status)).ok_or_else(|| {
            let names: Vec<&str> = self.lanes.iter().map(|lane| lane.name.as_str()).collect();
            CoreError::invalid(format!("No lane '{wanted}' in {}. Lanes: {}.", self.project.key, names.join(", ")))
        })
    }

    /// For filtering: the lane with this name, or every lane with this status ("doing" is In Progress
    /// and Review).
    fn lanes_matching(&self, wanted: &str) -> Result<Vec<String>, CoreError> {
        let lane = self.lane(wanted)?;
        if lane.name.eq_ignore_ascii_case(wanted.trim()) {
            return Ok(vec![lane.id.clone()]);
        }
        Ok(self.lanes.iter().filter(|other| other.status == lane.status).map(|other| other.id.clone()).collect())
    }

    /// A label by name, any case.
    fn label(&self, name: &str) -> Result<&TaskLabel, CoreError> {
        self.labels.iter().find(|label| label.name.eq_ignore_ascii_case(name.trim())).ok_or_else(|| {
            let known: Vec<&str> = self.labels.iter().map(|label| label.name.as_str()).collect();
            CoreError::invalid(format!(
                "No label '{name}' in {}. Labels: {}.",
                self.project.key,
                if known.is_empty() { "none yet".to_string() } else { known.join(", ") }
            ))
        })
    }

    /// Refuses a name another label of the project has, any case.
    fn refuse_taken(&self, name: &str, except: Option<&str>) -> Result<(), CoreError> {
        match self
            .labels
            .iter()
            .find(|label| label.name.eq_ignore_ascii_case(name) && Some(label.id.as_str()) != except)
        {
            Some(label) => {
                Err(CoreError::invalid(format!("{} already has a label '{}'.", self.project.key, label.name)))
            }
            None => Ok(()),
        }
    }

    fn label_json(&self, label: &TaskLabel) -> Value {
        json!({ "project": self.project.key, "name": label.name, "color": label.color })
    }

    fn label_ids(&self, names: &[String]) -> Result<Vec<String>, CoreError> {
        names.iter().map(|name| self.label(name).map(|label| label.id.clone())).collect()
    }

    fn module_id(&self, name: &str) -> Result<Option<String>, CoreError> {
        if name.trim().is_empty() {
            return Ok(None);
        }
        self.modules
            .iter()
            .find(|module| module.name.eq_ignore_ascii_case(name.trim()))
            .map(|module| Some(module.id.clone()))
            .ok_or_else(|| {
                let known: Vec<&str> = self.modules.iter().map(|module| module.name.as_str()).collect();
                CoreError::invalid(format!(
                    "No module '{name}' in {}. Modules: {}.",
                    self.project.key,
                    if known.is_empty() { "none yet".to_string() } else { known.join(", ") }
                ))
            })
    }
}

fn project_by_key(store: &ProjectStore, key: &str) -> Result<Project, CoreError> {
    let projects = store.projects(true)?;
    projects
        .iter()
        .find(|project| project.key.eq_ignore_ascii_case(key.trim()))
        .or_else(|| projects.iter().find(|project| project.name.eq_ignore_ascii_case(key.trim())))
        .cloned()
        .ok_or_else(|| {
            let keys: Vec<String> =
                projects.iter().filter(|p| !p.archived).map(|p| format!("{} ({})", p.key, p.name)).collect();
            let known = if keys.is_empty() { "none yet; create one in the app".to_string() } else { keys.join(", ") };
            CoreError::invalid(format!("No project '{key}'. Projects: {known}."))
        })
}

/// `WEB-12` → the project's context and the task.
fn find_task(store: &ProjectStore, id: &str) -> Result<(Context, TaskItem), CoreError> {
    let id = id.trim();
    let (key, number) = id
        .rsplit_once('-')
        .and_then(|(key, number)| number.parse::<i64>().ok().map(|number| (key, number)))
        .ok_or_else(|| CoreError::invalid(format!("'{id}' is not a task id. Ids look like WEB-12.")))?;
    let context = Context::load(store, project_by_key(store, key)?)?;
    let task = store
        .tasks(context.project.id.clone())?
        .into_iter()
        .chain(store.archived_tasks(context.project.id.clone())?)
        .find(|task| task.number == number)
        .ok_or_else(|| CoreError::invalid(format!("No task {id}.")))?;
    Ok((context, task))
}

fn parse_priority(text: &str) -> Result<Priority, CoreError> {
    let text = text.trim().to_lowercase();
    let text = if text == "no priority" || text.is_empty() { "none".to_string() } else { text };
    Priority::parse(&text)
        .ok_or_else(|| CoreError::invalid(format!("Priority '{text}' is not one of none, low, medium, high, urgent.")))
}

fn parse_kind(text: &str) -> Result<TaskKind, CoreError> {
    let text = text.trim().to_lowercase();
    TaskKind::parse(&text)
        .ok_or_else(|| CoreError::invalid(format!("Type '{text}' is not one of task, bug, feature, improvement.")))
}

fn list_projects(store: &ProjectStore) -> Result<Value, CoreError> {
    let mut projects = Vec::new();
    for project in store.projects(false)? {
        let context = Context::load(store, project)?;
        let tasks = store.tasks(context.project.id.clone())?;
        let open = tasks.iter().filter(|task| task.status != TaskStatus::Done).count();
        projects.push(json!({
            "key": context.project.key,
            "name": context.project.name,
            "open_tasks": open,
            "done_tasks": tasks.len() - open,
            "lanes": context.lanes.iter().map(|lane| json!({ "name": lane.name, "status": lane.status.as_str() })).collect::<Vec<_>>(),
            "labels": context.labels.iter().map(|label| label.name.clone()).collect::<Vec<_>>(),
            "modules": context.modules.iter().map(|module| module.name.clone()).collect::<Vec<_>>(),
        }));
    }
    Ok(json!(projects))
}

const SORTS: [&str; 6] = ["board", "newest", "oldest", "updated", "due", "priority"];

/// The date filters of `list_tasks`, resolved to days and to local-midnight milliseconds.
#[derive(Default)]
struct DateFilters {
    due: (Option<String>, Option<String>),
    no_due: bool,
    created: (Option<i64>, Option<i64>),
    updated: (Option<i64>, Option<i64>),
    completed: (Option<i64>, Option<i64>),
}

impl DateFilters {
    fn read(args: &Args) -> Result<Self, CoreError> {
        let given = |key: &str| args.text(key).filter(|text| !text.trim().is_empty());
        let today = dates::today()?;
        let day = |key: &str| -> Result<Option<String>, CoreError> {
            let Some(text) = given(key) else { return Ok(None) };
            dates::resolve_day(&text, &today).map(Some).map_err(|error| CoreError::invalid(format!("{key}: {error}")))
        };
        let range = |name: &str| -> Result<(Option<i64>, Option<i64>), CoreError> {
            Ok((
                day(&format!("{name}_from"))?.map(|d| dates::day_start_millis(&d)).transpose()?,
                day(&format!("{name}_to"))?.map(|d| dates::day_end_millis(&d)).transpose()?,
            ))
        };
        Ok(DateFilters {
            due: (day("due_from")?, day("due_to")?),
            no_due: args.flag("no_due"),
            created: range("created")?,
            updated: range("updated")?,
            completed: range("completed")?,
        })
    }

    fn wants_done(&self) -> bool {
        self.completed.0.is_some() || self.completed.1.is_some()
    }

    fn matches(&self, task: &TaskItem) -> bool {
        // From is inclusive (midnight starting the day), to is exclusive (midnight ending it).
        let within = |at: Option<i64>, (from, to): (Option<i64>, Option<i64>)| {
            if from.is_none() && to.is_none() {
                return true;
            }
            at.is_some_and(|at| from.is_none_or(|from| at >= from) && to.is_none_or(|to| at < to))
        };
        let due_ok = match (&self.due, &task.due_date) {
            ((None, None), _) => true,
            (_, None) => false,
            ((from, to), Some(due)) => {
                from.as_ref().is_none_or(|from| due >= from) && to.as_ref().is_none_or(|to| due <= to)
            }
        };
        due_ok
            && (!self.no_due || task.due_date.is_none())
            && within(Some(task.created_at), self.created)
            && within(Some(task.updated_at), self.updated)
            && within(task.completed_at, self.completed)
    }
}

fn priority_rank(priority: Priority) -> u8 {
    match priority {
        Priority::Urgent => 0,
        Priority::High => 1,
        Priority::Medium => 2,
        Priority::Low => 3,
        Priority::NoPriority => 4,
    }
}

fn list_tasks(store: &ProjectStore, args: &Args) -> Result<Value, CoreError> {
    let context = Context::load(store, project_by_key(store, &args.required("project")?)?)?;
    let lanes = args.text("status").filter(|s| !s.is_empty()).map(|s| context.lanes_matching(&s)).transpose()?;
    // The command sends `labels` (from --label); MCP sends `label`.
    let label_names = args.text("label").filter(|s| !s.is_empty()).map(|s| vec![s]).or_else(|| args.list("labels"));
    let label = label_names.filter(|names| !names.is_empty()).map(|names| context.label_ids(&names)).transpose()?;
    let module = args.text("module").filter(|s| !s.is_empty()).map(|s| context.module_id(&s)).transpose()?.flatten();
    let dates = DateFilters::read(args)?;
    let sort = args.text("sort").filter(|s| !s.is_empty()).unwrap_or_else(|| "board".into()).to_lowercase();
    if !SORTS.contains(&sort.as_str()) {
        return Err(CoreError::invalid(format!("Unknown sort '{sort}'. Use one of: {}.", SORTS.join(", "))));
    }
    let limit = match args.0.get("limit") {
        None | Some(Value::Null) => usize::MAX,
        Some(value) => value
            .as_u64()
            .filter(|limit| *limit > 0)
            .map(|limit| limit as usize)
            .ok_or_else(|| CoreError::invalid("limit must be a whole number above 0."))?,
    };
    let include_done = args.flag("include_done")
        || dates.wants_done()
        || lanes.as_ref().is_some_and(|ids| {
            context.lanes.iter().any(|lane| ids.contains(&lane.id) && lane.status == TaskStatus::Done)
        });
    let archived = args.flag("archived");
    let mut tasks = if archived {
        store.archived_tasks(context.project.id.clone())?
    } else {
        // Board order: lane by lane, then each lane's order.
        let mut tasks = store.tasks(context.project.id.clone())?;
        tasks.sort_by_key(|task| {
            (context.lanes.iter().position(|lane| lane.id == task.lane_id).unwrap_or(usize::MAX), task.sort_order)
        });
        tasks
    };
    tasks.retain(|task| {
        (archived || include_done || task.status != TaskStatus::Done)
            && lanes.as_ref().is_none_or(|ids| ids.contains(&task.lane_id))
            && label.as_ref().is_none_or(|ids| ids.iter().all(|id| task.label_ids.contains(id)))
            && module.as_ref().is_none_or(|id| task.module_id.as_ref() == Some(id))
            && dates.matches(task)
    });
    // Stable sorts, so ties keep board order.
    match sort.as_str() {
        "newest" => tasks.sort_by_key(|task| std::cmp::Reverse((task.created_at, task.number))),
        "oldest" => tasks.sort_by_key(|task| (task.created_at, task.number)),
        "updated" => tasks.sort_by_key(|task| std::cmp::Reverse(task.updated_at)),
        "due" => tasks.sort_by(|a, b| {
            (a.due_date.is_none(), &a.due_date, a.due_time.is_none(), &a.due_time).cmp(&(
                b.due_date.is_none(),
                &b.due_date,
                b.due_time.is_none(),
                &b.due_time,
            ))
        }),
        "priority" => tasks.sort_by_key(|task| priority_rank(task.priority)),
        _ => {}
    }
    Ok(json!(tasks.iter().take(limit).map(|task| context.task_json(task, false)).collect::<Vec<_>>()))
}

fn get_task(store: &ProjectStore, args: &Args) -> Result<Value, CoreError> {
    let (context, task) = find_task(store, &args.required("id")?)?;
    let mut value = context.task_json(&task, true);
    let since = match args.text("history_since").filter(|text| !text.trim().is_empty()) {
        Some(text) => dates::day_start_millis(&dates::resolve_day(&text, &dates::today()?)?)?,
        None => i64::MIN,
    };
    value["history"] = json!(
        store
            .task_history(task.id.clone())?
            .into_iter()
            .filter(|change| change.at >= since)
            .map(|change| json!({ "at": change.at, "field": change.field, "from": change.old_value, "to": change.new_value }))
            .collect::<Vec<_>>()
    );
    Ok(value)
}

fn search_tasks(store: &ProjectStore, args: &Args) -> Result<Value, CoreError> {
    let limit = args.0.get("limit").and_then(Value::as_u64).unwrap_or(20).min(100) as u32;
    let found = store.search(args.required("query")?, limit)?;
    let projects = store.projects(false)?;
    let mut results = Vec::new();
    for task in found.tasks {
        if let Some(project) = projects.iter().find(|project| project.id == task.project_id) {
            results.push(Context::load(store, project.clone())?.task_json(&task, false));
        }
    }
    Ok(json!(results))
}

fn create_task(store: &ProjectStore, args: &Args) -> Result<Value, CoreError> {
    let context = Context::load(store, project_by_key(store, &args.required("project")?)?)?;
    let lane = match args.text("status").filter(|s| !s.is_empty()) {
        Some(status) => context.lane(&status)?.clone(),
        None => context.lane("todo").or_else(|_| context.lane("backlog"))?.clone(),
    };
    // Check everything before creating, so a bad label leaves no half-made task behind.
    let labels = args.list("labels").map(|names| context.label_ids(&names)).transpose()?;
    let module = args.text("module").map(|name| context.module_id(&name)).transpose()?.flatten();
    let priority = args.text("priority").map(|p| parse_priority(&p)).transpose()?;
    let kind = args.text("type").map(|k| parse_kind(&k)).transpose()?;
    let due = args
        .text("due")
        .filter(|d| !d.trim().is_empty())
        .map(|d| dates::resolve_due(&d, &dates::today()?))
        .transpose()?;

    let created = store.create_task(lane.id.clone(), args.required("title")?, args.flag("top"))?;
    let task = TaskItem {
        notes: args.text("notes").unwrap_or_default(),
        priority: priority.unwrap_or(created.priority),
        kind: kind.unwrap_or(created.kind),
        due_date: due.as_ref().map(|(day, _)| day.clone()),
        due_time: due.and_then(|(_, time)| time),
        module_id: module,
        ..created.clone()
    };
    let mut task = if task != created { store.update_task(task)? } else { task };
    if let Some(labels) = labels.filter(|labels| !labels.is_empty()) {
        task = store.set_task_labels(task.id.clone(), labels)?;
    }
    Ok(context.task_json(&task, true))
}

fn update_task(store: &ProjectStore, args: &Args) -> Result<Value, CoreError> {
    let (context, saved) = find_task(store, &args.required("id")?)?;
    let mut task = saved.clone();
    if let Some(title) = args.text("title") {
        task.title = title;
    }
    if let Some(notes) = args.text("notes") {
        task.notes = notes;
    }
    if let Some(more) = args.text("append_notes").filter(|text| !text.trim().is_empty()) {
        task.notes = if task.notes.trim().is_empty() { more } else { format!("{}\n\n{}", task.notes.trim_end(), more) };
    }
    if let Some(priority) = args.text("priority") {
        task.priority = parse_priority(&priority)?;
    }
    if let Some(kind) = args.text("type") {
        task.kind = parse_kind(&kind)?;
    }
    if let Some(due) = args.text("due") {
        (task.due_date, task.due_time) = if due.trim().is_empty() {
            (None, None)
        } else {
            let (day, time) = dates::resolve_due(&due, &dates::today()?)?;
            (Some(day), time)
        };
    }
    if let Some(module) = args.text("module") {
        task.module_id = context.module_id(&module)?;
    }
    let mut labels = task.label_ids.clone();
    if let Some(names) = args.list("labels") {
        labels = context.label_ids(&names)?;
    }
    for id in args.list("add_labels").map(|names| context.label_ids(&names)).transpose()?.unwrap_or_default() {
        if !labels.contains(&id) {
            labels.push(id);
        }
    }
    let removed = args.list("remove_labels").map(|names| context.label_ids(&names)).transpose()?.unwrap_or_default();
    labels.retain(|id| !removed.contains(id));
    let lane =
        args.text("status").filter(|s| !s.is_empty()).map(|status| context.lane(&status).cloned()).transpose()?;

    if task != saved {
        task = store.update_task(task)?;
    }
    let mut sorted_old = saved.label_ids.clone();
    sorted_old.sort();
    let mut sorted_new = labels.clone();
    sorted_new.sort();
    if sorted_old != sorted_new {
        task = store.set_task_labels(task.id.clone(), labels)?;
    }
    if let Some(lane) = lane.filter(|lane| lane.id != task.lane_id) {
        task = store.move_task(task.id.clone(), lane.id, 0)?;
    }
    Ok(context.task_json(&task, true))
}

fn archive_task(store: &ProjectStore, args: &Args) -> Result<Value, CoreError> {
    let (context, task) = find_task(store, &args.required("id")?)?;
    Ok(context.task_json(&store.archive_task(task.id)?, true))
}

fn restore_task(store: &ProjectStore, args: &Args) -> Result<Value, CoreError> {
    let (context, task) = find_task(store, &args.required("id")?)?;
    Ok(context.task_json(&store.restore_task(task.id)?, true))
}

fn delete_task(store: &ProjectStore, args: &Args) -> Result<Value, CoreError> {
    let (context, task) = find_task(store, &args.required("id")?)?;
    let id = format!("{}-{}", context.project.key, task.number);
    store.delete_task(task.id)?;
    Ok(json!({ "deleted": id }))
}

fn parse_color(text: &str) -> Result<String, CoreError> {
    let color = text.trim().to_lowercase().replace("grey", "gray");
    if LABEL_COLORS.contains(&color.as_str()) {
        Ok(color)
    } else {
        Err(CoreError::invalid(format!("Color '{}' is not one of {}.", text.trim(), LABEL_COLORS.join(", "))))
    }
}

fn create_label(store: &ProjectStore, args: &Args) -> Result<Value, CoreError> {
    let context = Context::load(store, project_by_key(store, &args.required("project")?)?)?;
    let name = args.required("name")?.trim().to_string();
    context.refuse_taken(&name, None)?;
    let color = match args.text("color").filter(|color| !color.trim().is_empty()) {
        Some(color) => parse_color(&color)?,
        None => LABEL_COLORS
            .iter()
            .find(|token| !context.labels.iter().any(|label| label.color == **token))
            .unwrap_or(&"blue")
            .to_string(),
    };
    let label = store.create_label(context.project.id.clone(), name, color)?;
    Ok(context.label_json(&label))
}

fn update_label(store: &ProjectStore, args: &Args) -> Result<Value, CoreError> {
    let context = Context::load(store, project_by_key(store, &args.required("project")?)?)?;
    let label = context.label(&args.required("label")?)?.clone();
    let name = args.text("name").map(|name| name.trim().to_string()).filter(|name| !name.is_empty());
    if let Some(name) = &name {
        context.refuse_taken(name, Some(&label.id))?;
    }
    let color =
        args.text("color").filter(|color| !color.trim().is_empty()).map(|color| parse_color(&color)).transpose()?;
    let updated = store.update_label(TaskLabel {
        name: name.unwrap_or_else(|| label.name.clone()),
        color: color.unwrap_or_else(|| label.color.clone()),
        ..label
    })?;
    Ok(context.label_json(&updated))
}

/// Deletes a label and takes it off every work item. For the command only, behind `--yes`.
fn delete_label(store: &ProjectStore, args: &Args) -> Result<Value, CoreError> {
    let context = Context::load(store, project_by_key(store, &args.required("project")?)?)?;
    let label = context.label(&args.required("label")?)?.clone();
    store.delete_label(label.id)?;
    Ok(json!({ "project": context.project.key, "deleted_label": label.name }))
}

// MARK: MCP

/// Answers one MCP (JSON-RPC 2.0) message. Notifications get no answer.
pub fn handle_mcp(store: &Arc<ProjectStore>, message: &Value) -> Option<Value> {
    let id = message.get("id").cloned();
    let method = message.get("method").and_then(Value::as_str).unwrap_or("");
    let params = message.get("params").cloned().unwrap_or(Value::Null);
    let result = match method {
        "initialize" => Ok(json!({
            "protocolVersion": params.get("protocolVersion").and_then(Value::as_str).unwrap_or("2025-06-18"),
            "capabilities": { "tools": {} },
            "serverInfo": { "name": "openboard", "version": env!("CARGO_PKG_VERSION") },
            "instructions": guide(),
        })),
        "ping" => Ok(json!({})),
        "tools/list" => Ok(json!({
            "tools": TOOLS.iter().map(|tool| json!({
                "name": tool.name,
                "description": tool.description,
                "inputSchema": (tool.schema)(),
            })).collect::<Vec<_>>()
        })),
        "tools/call" => {
            let name = params.get("name").and_then(Value::as_str).unwrap_or("");
            let args = params.get("arguments").cloned().unwrap_or_else(|| json!({}));
            // Tool errors are answers the agent can read and fix, not protocol errors.
            let (text, is_error) = if TOOLS.iter().any(|tool| tool.name == name) {
                match call(store, name, &args) {
                    Ok(value) => (serde_json::to_string_pretty(&value).unwrap_or_default(), false),
                    Err(error) => (error.to_string(), true),
                }
            } else {
                (format!("Unknown tool '{name}'."), true)
            };
            Ok(json!({ "content": [{ "type": "text", "text": text }], "isError": is_error }))
        }
        _ if id.is_none() => return None,
        _ => Err(json!({ "code": -32601, "message": format!("Method not found: {method}") })),
    };
    let id = id?;
    Some(match result {
        Ok(result) => json!({ "jsonrpc": "2.0", "id": id, "result": result }),
        Err(error) => json!({ "jsonrpc": "2.0", "id": id, "error": error }),
    })
}

// MARK: Command line

/// What a command line asks for.
#[derive(Debug, PartialEq)]
pub enum Command {
    Help,
    Mcp,
    Tool(&'static str, Value),
    /// Delete needs `--yes`; without it the command explains instead.
    Refused(String),
}

/// Turns `openboard edit WEB-12 --title X --add-label Bug` into a tool and its arguments. `--store`
/// is taken out before this.
pub fn parse_command(args: &[String]) -> Result<Command, CoreError> {
    let Some((command, rest)) = args.split_first() else { return Ok(Command::Help) };
    let mut positional = Vec::new();
    let mut options = Map::new();
    let mut index = 0;
    while index < rest.len() {
        let arg = &rest[index];
        if let Some(name) = arg.strip_prefix("--") {
            let key = name.replace('-', "_");
            match key.as_str() {
                "all" | "top" | "yes" | "archived" => {
                    options.insert(key, json!(true));
                }
                "no_due" => {
                    options.insert("due".into(), json!(""));
                }
                "no_module" => {
                    options.insert("module".into(), json!(""));
                }
                _ => {
                    let value =
                        rest.get(index + 1).ok_or_else(|| CoreError::invalid(format!("--{name} needs a value.")))?;
                    index += 1;
                    let key = match key.as_str() {
                        "label" => "labels".to_string(),
                        "add_label" => "add_labels".to_string(),
                        "remove_label" => "remove_labels".to_string(),
                        _ => key,
                    };
                    if key.ends_with("labels") {
                        let list = options.entry(key).or_insert_with(|| json!([]));
                        if let Some(items) = list.as_array_mut() {
                            items.extend(value.split(',').map(|part| json!(part.trim())));
                        }
                    } else if key == "limit" {
                        options.insert(
                            key,
                            json!(value.parse::<u64>().map_err(|_| CoreError::invalid("--limit takes a number."))?),
                        );
                    } else {
                        options.insert(key, json!(value));
                    }
                }
            }
        } else {
            positional.push(arg.clone());
        }
        index += 1;
    }
    let need = |count: usize, usage: &str| -> Result<(), CoreError> {
        if positional.len() < count { Err(CoreError::invalid(format!("Usage: openboard {usage}"))) } else { Ok(()) }
    };
    let tool = match command.as_str() {
        "help" | "--help" | "-h" => return Ok(Command::Help),
        "mcp" => return Ok(Command::Mcp),
        "projects" => "list_projects",
        "tasks" => {
            need(
                1,
                "tasks <PROJECT> [--status S] [--label L] [--module M] [--all] [--due-from D] [--due-to D] [--no-due] \
                 [--created-from D] [--created-to D] [--updated-from D] [--updated-to D] [--completed-from D] \
                 [--completed-to D] [--sort board|newest|oldest|updated|due|priority] [--limit N]",
            )?;
            options.insert("project".into(), json!(positional[0]));
            // On `tasks`, --no-due is a filter, not "clear the due date".
            if options.get("due").is_some_and(|due| due == "") {
                options.remove("due");
                options.insert("no_due".into(), json!(true));
            }
            if options.remove("all").is_some() {
                options.insert("include_done".into(), json!(true));
            }
            "list_tasks"
        }
        "show" | "history" => {
            need(1, "show <ID>")?;
            options.insert("id".into(), json!(positional[0]));
            "get_task"
        }
        "search" => {
            need(1, "search <WORDS> [--limit N]")?;
            options.insert("query".into(), json!(positional.join(" ")));
            "search_tasks"
        }
        "add" => {
            need(
                2,
                "add <PROJECT> <TITLE> [--notes …] [--status …] [--priority …] [--type …] [--due …] [--label …] [--module …]",
            )?;
            options.insert("project".into(), json!(positional[0]));
            options.insert("title".into(), json!(positional[1..].join(" ")));
            "create_task"
        }
        "edit" => {
            need(1, "edit <ID> [--title …] [--notes …] [--append-notes …] [--status …] [--priority …] [--label …] …")?;
            options.insert("id".into(), json!(positional[0]));
            "update_task"
        }
        "move" => {
            need(2, "move <ID> <LANE OR STATUS>")?;
            options.insert("id".into(), json!(positional[0]));
            options.insert("status".into(), json!(positional[1..].join(" ")));
            "update_task"
        }
        "done" => {
            need(1, "done <ID>")?;
            options.insert("id".into(), json!(positional[0]));
            options.insert("status".into(), json!("done"));
            "update_task"
        }
        "archive" | "restore" => {
            need(1, &format!("{command} <ID>"))?;
            options.insert("id".into(), json!(positional[0]));
            if command == "archive" { "archive_task" } else { "restore_task" }
        }
        "delete" => {
            need(1, "delete <ID> --yes")?;
            if options.remove("yes").is_none() {
                return Ok(Command::Refused(format!(
                    "Deleting {} can't be undone. Run `openboard delete {} --yes` to confirm.",
                    positional[0], positional[0]
                )));
            }
            options.insert("id".into(), json!(positional[0]));
            "delete_task"
        }
        "label" => {
            need(2, "label <PROJECT> <NAME> [--color …]")?;
            options.insert("project".into(), json!(positional[0]));
            options.insert("name".into(), json!(positional[1..].join(" ")));
            "create_label"
        }
        "edit-label" => {
            need(2, "edit-label <PROJECT> <LABEL> [--name …] [--color …]")?;
            options.insert("project".into(), json!(positional[0]));
            options.insert("label".into(), json!(positional[1..].join(" ")));
            "update_label"
        }
        "delete-label" => {
            need(2, "delete-label <PROJECT> <LABEL> --yes")?;
            let label = positional[1..].join(" ");
            if options.remove("yes").is_none() {
                return Ok(Command::Refused(format!(
                    "Deleting the label '{label}' takes it off every work item in {} and can't be undone. Run `openboard delete-label {} \"{label}\" --yes` to confirm.",
                    positional[0], positional[0]
                )));
            }
            options.insert("project".into(), json!(positional[0]));
            options.insert("label".into(), json!(label));
            "delete_label"
        }
        other => return Err(CoreError::invalid(format!("Unknown command '{other}'. Run `openboard help`."))),
    };
    Ok(Command::Tool(tool, Value::Object(options)))
}

#[cfg(test)]
mod tests {
    #[test]
    fn the_built_in_guide_stops_before_the_notes_for_code_changes() {
        let guide = super::guide();
        assert!(guide.starts_with("# Working with OpenBoard tasks"));
        assert!(guide.contains("## Where the data is"));
        assert!(!guide.contains("Working on OpenBoard's code"));
        assert!(!guide.contains("<!--"));
    }

    use super::*;
    use crate::store::IN_MEMORY;

    fn store() -> Arc<ProjectStore> {
        let store = ProjectStore::open(IN_MEMORY.into()).unwrap();
        let project = store.create_project("Website".into()).unwrap();
        let project = store.update_project(Project { key: "WEB".into(), ..project }).unwrap();
        store.create_label(project.id.clone(), "Bug".into(), "red".into()).unwrap();
        store.create_label(project.id.clone(), "Design".into(), "pink".into()).unwrap();
        store.create_module(project.id.clone(), "Launch".into(), String::new()).unwrap();
        store
    }

    fn run(store: &Arc<ProjectStore>, tool: &str, args: Value) -> Result<Value, CoreError> {
        call(store, tool, &args)
    }

    #[test]
    fn agents_create_edit_and_move_tasks_by_names() {
        let store = store();
        let created = run(
            &store,
            "create_task",
            json!({
                "project": "web", "title": "Fix the header", "priority": "high", "type": "bug",
                "labels": ["bug"], "module": "launch", "due": "2026-12-01", "notes": "Repro on Safari."
            }),
        )
        .unwrap();
        assert_eq!(created["id"], "WEB-1");
        assert_eq!((created["status"].as_str(), created["lane"].as_str()), (Some("todo"), Some("To Do")));
        assert_eq!((created["priority"].as_str(), created["type"].as_str()), (Some("high"), Some("bug")));
        assert_eq!(created["labels"], json!(["Bug"]));
        assert_eq!(created["module"], "Launch");

        let updated = run(
            &store,
            "update_task",
            json!({
                "id": "web-1", "title": "Fix the sticky header", "append_notes": "Also on Chrome.",
                "add_labels": ["Design"], "remove_labels": ["Bug"], "status": "In Progress", "due": ""
            }),
        )
        .unwrap();
        assert_eq!(updated["title"], "Fix the sticky header");
        assert_eq!(updated["notes"], "Repro on Safari.\n\nAlso on Chrome.");
        assert_eq!(updated["labels"], json!(["Design"]));
        assert_eq!(updated["status"], "doing");
        assert_eq!(updated["due"], Value::Null);

        let task = run(&store, "get_task", json!({ "id": "WEB-1" })).unwrap();
        let fields: Vec<&str> =
            task["history"].as_array().unwrap().iter().filter_map(|c| c["field"].as_str()).collect();
        for field in ["created", "title", "notes", "labels", "status", "due date", "priority", "type", "module"] {
            assert!(fields.contains(&field), "history has no {field}: {fields:?}");
        }

        let web = store.projects(false).unwrap().remove(0);
        store.create_lane(web.id.clone(), "Review".into(), TaskStatus::Doing).unwrap();
        run(
            &store,
            "create_task",
            json!({ "project": "WEB", "title": "In review", "status": "Review", "labels": "Bug" }),
        )
        .unwrap();
        let doing = run(&store, "list_tasks", json!({ "project": "WEB", "status": "doing" })).unwrap();
        assert_eq!(doing.as_array().unwrap().len(), 2, "doing covers In Progress and Review: {doing}");
        assert_eq!(
            run(&store, "list_tasks", json!({ "project": "WEB", "status": "review" }))
                .unwrap()
                .as_array()
                .unwrap()
                .len(),
            1
        );
        assert_eq!(
            run(&store, "list_tasks", json!({ "project": "WEB", "labels": ["Bug"] })).unwrap()[0]["id"],
            "WEB-2"
        );
        assert!(run(&store, "list_tasks", json!({ "project": "WEB", "label": "Nope" })).is_err());
        run(&store, "delete_task", json!({ "id": "WEB-2" })).unwrap();

        run(&store, "update_task", json!({ "id": "WEB-1", "status": "done" })).unwrap();
        assert_eq!(run(&store, "list_tasks", json!({ "project": "WEB" })).unwrap(), json!([]));
        assert_eq!(
            run(&store, "list_tasks", json!({ "project": "WEB", "include_done": true }))
                .unwrap()
                .as_array()
                .unwrap()
                .len(),
            1
        );
        assert_eq!(
            run(&store, "list_tasks", json!({ "project": "WEB", "status": "done" })).unwrap().as_array().unwrap().len(),
            1
        );
        assert_eq!(run(&store, "search_tasks", json!({ "query": "sticky" })).unwrap()[0]["id"], "WEB-1");
        assert_eq!(run(&store, "list_projects", json!({})).unwrap()[0]["done_tasks"], 1);
    }

    #[test]
    fn agents_list_by_dates_sort_and_limit() {
        let store = store();
        let add = |title: &str, due: &str| {
            run(&store, "create_task", json!({ "project": "WEB", "title": title, "due": due })).unwrap();
        };
        add("Old, overdue", "2026-01-10");
        add("Due soon", "2026-12-15 14:30");
        add("No date", "");
        add("Far off", "2027-06-01");
        let today = dates::today().unwrap();
        let day = |offset: &str| dates::resolve_day(offset, &today).unwrap();
        let start = |offset: &str| dates::day_start_millis(&day(offset)).unwrap();
        // WEB-1 was made and last touched 30 days ago; WEB-2 made 10 days ago, edited today.
        store.execute_for_test(&format!(
            "UPDATE task SET created_at = {old} WHERE number = 1;
             UPDATE task SET created_at = {ten} WHERE number = 2;
             UPDATE task_change SET at = {old} WHERE task_id = (SELECT id FROM task WHERE number = 1);
             UPDATE task_change SET at = {ten} WHERE task_id = (SELECT id FROM task WHERE number = 2);",
            old = start("-30d") + 60_000,
            ten = start("-10d") + 60_000,
        ));
        run(&store, "update_task", json!({ "id": "WEB-2", "priority": "urgent" })).unwrap();
        let ids = |args: Value| -> Vec<String> {
            let mut args = args;
            args["project"] = json!("WEB");
            run(&store, "list_tasks", args)
                .unwrap()
                .as_array()
                .unwrap()
                .iter()
                .map(|task| task["id"].as_str().unwrap().to_string())
                .collect()
        };

        assert_eq!(ids(json!({ "due_to": "2026-12-31" })), ["WEB-1", "WEB-2"]);
        assert_eq!(ids(json!({ "due_from": "2026-12-15", "due_to": "2026-12-15" })), ["WEB-2"]);
        assert_eq!(ids(json!({ "no_due": true })), ["WEB-3"]);
        assert_eq!(ids(json!({ "updated_from": "today" })), ["WEB-2", "WEB-3", "WEB-4"]);
        assert_eq!(ids(json!({ "updated_to": "-1d" })), ["WEB-1"]);
        assert_eq!(ids(json!({ "created_from": "-14d", "created_to": "-7d" })), ["WEB-2"]);
        assert_eq!(ids(json!({ "sort": "oldest", "limit": 2 })), ["WEB-1", "WEB-2"]);
        assert_eq!(ids(json!({ "sort": "newest", "limit": 1 })), ["WEB-4"]);
        assert_eq!(ids(json!({ "sort": "due" })), ["WEB-1", "WEB-2", "WEB-4", "WEB-3"]);
        assert_eq!(ids(json!({ "sort": "priority", "limit": 1 })), ["WEB-2"]);
        assert_eq!(ids(json!({ "sort": "updated", "updated_from": "-60d" }))[3], "WEB-1");

        run(&store, "update_task", json!({ "id": "WEB-3", "status": "done" })).unwrap();
        assert_eq!(ids(json!({ "completed_from": "today" })), ["WEB-3"], "completed filters include done items");
        assert!(ids(json!({ "completed_to": "-1d" })).is_empty());

        for bad in [json!({ "due_from": "someday" }), json!({ "sort": "random" }), json!({ "limit": 0 })] {
            let mut args = bad.clone();
            args["project"] = json!("WEB");
            assert!(run(&store, "list_tasks", args).is_err(), "{bad} should be refused");
        }

        let task = run(&store, "get_task", json!({ "id": "WEB-2" })).unwrap();
        assert_eq!(task["due"], "2026-12-15 14:30");
        assert_eq!(task["history"].as_array().unwrap().len(), 3, "created, due date, priority");
        let recent = run(&store, "get_task", json!({ "id": "WEB-2", "history_since": "today" })).unwrap();
        assert_eq!(recent["history"].as_array().unwrap().len(), 1);
        assert_eq!(recent["history"][0]["field"], "priority");

        let tomorrow = run(&store, "update_task", json!({ "id": "WEB-3", "due": "tomorrow 09:00" })).unwrap();
        assert_eq!(tomorrow["due"], format!("{} 09:00", day("+1d")));
    }

    #[test]
    fn bad_names_explain_what_exists_and_change_nothing() {
        let store = store();
        let error =
            run(&store, "create_task", json!({ "project": "WEB", "title": "X", "labels": ["Nope"] })).unwrap_err();
        assert!(error.to_string().contains("Labels: Bug, Design"), "{error}");
        assert!(
            run(&store, "list_tasks", json!({ "project": "WEB", "include_done": true }))
                .unwrap()
                .as_array()
                .unwrap()
                .is_empty()
        );

        assert!(
            run(&store, "create_task", json!({ "project": "NOPE", "title": "X" }))
                .unwrap_err()
                .to_string()
                .contains("WEB (Website)")
        );
        assert!(run(&store, "get_task", json!({ "id": "WEB" })).unwrap_err().to_string().contains("look like WEB-12"));
        assert!(run(&store, "update_task", json!({ "id": "WEB-9" })).is_err());
        assert!(
            run(&store, "create_task", json!({ "project": "WEB", "title": "X", "status": "later" }))
                .unwrap_err()
                .to_string()
                .contains("Lanes:")
        );
        assert!(run(&store, "create_task", json!({ "project": "WEB", "title": "X", "priority": "huge" })).is_err());
        assert!(run(&store, "create_task", json!({ "project": "WEB", "title": "X", "due": "2026-13-01" })).is_err());
        assert!(run(&store, "create_task", json!({ "project": "WEB", "title": "  " })).is_err());
        assert!(
            run(&store, "list_tasks", json!({ "project": "WEB", "include_done": true }))
                .unwrap()
                .as_array()
                .unwrap()
                .is_empty()
        );

        run(&store, "create_task", json!({ "project": "WEB", "title": "Keep" })).unwrap();
        // Archive hides it, get_task still finds it, restore brings it back.
        assert_eq!(run(&store, "archive_task", json!({ "id": "WEB-1" })).unwrap()["archived"], true);
        assert!(run(&store, "list_tasks", json!({ "project": "WEB" })).unwrap().as_array().unwrap().is_empty());
        assert_eq!(run(&store, "list_tasks", json!({ "project": "WEB", "archived": true })).unwrap()[0]["id"], "WEB-1");
        assert_eq!(run(&store, "get_task", json!({ "id": "WEB-1" })).unwrap()["archived"], true);
        assert!(run(&store, "restore_task", json!({ "id": "WEB-1" })).unwrap().get("archived").is_none());
        assert_eq!(run(&store, "list_tasks", json!({ "project": "WEB" })).unwrap().as_array().unwrap().len(), 1);
        assert_eq!(run(&store, "delete_task", json!({ "id": "WEB-1" })).unwrap()["deleted"], "WEB-1");
        assert!(!TOOLS.iter().any(|tool| tool.name == "delete_task"));
    }

    fn argv(line: &str) -> Vec<String> {
        line.split('|').map(str::to_string).collect()
    }

    #[test]
    fn command_lines_become_tool_calls() {
        assert_eq!(parse_command(&[]).unwrap(), Command::Help);
        assert_eq!(
            parse_command(&argv("add|WEB|Fix the header|--label|Bug,Design|--priority|high|--top")).unwrap(),
            Command::Tool(
                "create_task",
                json!({
                    "project": "WEB", "title": "Fix the header", "labels": ["Bug", "Design"], "priority": "high", "top": true
                })
            )
        );
        assert_eq!(
            parse_command(&argv("edit|WEB-1|--add-label|Bug|--add-label|Docs|--no-due|--append-notes|Done.")).unwrap(),
            Command::Tool(
                "update_task",
                json!({ "id": "WEB-1", "add_labels": ["Bug", "Docs"], "due": "", "append_notes": "Done." })
            )
        );
        assert_eq!(
            parse_command(&argv("move|WEB-1|In|Progress")).unwrap(),
            Command::Tool("update_task", json!({ "id": "WEB-1", "status": "In Progress" }))
        );
        assert_eq!(
            parse_command(&argv("tasks|WEB|--all")).unwrap(),
            Command::Tool("list_tasks", json!({ "project": "WEB", "include_done": true }))
        );
        assert!(matches!(parse_command(&argv("delete|WEB-1")).unwrap(), Command::Refused(_)));
        assert_eq!(
            parse_command(&argv("archive|WEB-1")).unwrap(),
            Command::Tool("archive_task", json!({ "id": "WEB-1" }))
        );
        assert_eq!(
            parse_command(&argv("restore|WEB-1")).unwrap(),
            Command::Tool("restore_task", json!({ "id": "WEB-1" }))
        );
        assert_eq!(
            parse_command(&argv("tasks|WEB|--updated-from|-7d|--no-due|--sort|updated|--limit|5")).unwrap(),
            Command::Tool(
                "list_tasks",
                json!({ "project": "WEB", "updated_from": "-7d", "no_due": true, "sort": "updated", "limit": 5 })
            )
        );
        assert_eq!(
            parse_command(&argv("show|WEB-3|--history-since|today")).unwrap(),
            Command::Tool("get_task", json!({ "id": "WEB-3", "history_since": "today" }))
        );
        assert_eq!(
            parse_command(&argv("tasks|WEB|--archived")).unwrap(),
            Command::Tool("list_tasks", json!({ "project": "WEB", "archived": true }))
        );
        assert_eq!(
            parse_command(&argv("delete|WEB-1|--yes")).unwrap(),
            Command::Tool("delete_task", json!({ "id": "WEB-1" }))
        );
        assert_eq!(
            parse_command(&argv("label|WEB|Needs review|--color|teal")).unwrap(),
            Command::Tool("create_label", json!({ "project": "WEB", "name": "Needs review", "color": "teal" }))
        );
        assert_eq!(
            parse_command(&argv("edit-label|WEB|Needs review|--name|Review")).unwrap(),
            Command::Tool("update_label", json!({ "project": "WEB", "label": "Needs review", "name": "Review" }))
        );
        assert!(matches!(parse_command(&argv("delete-label|WEB|Bug")).unwrap(), Command::Refused(_)));
        assert_eq!(
            parse_command(&argv("delete-label|WEB|Bug|--yes")).unwrap(),
            Command::Tool("delete_label", json!({ "project": "WEB", "label": "Bug" }))
        );
        assert!(parse_command(&argv("label|WEB")).is_err());
        assert!(parse_command(&argv("add|WEB")).is_err());
        assert!(parse_command(&argv("edit|WEB-1|--title")).is_err());
        assert!(parse_command(&argv("frobnicate")).is_err());
    }

    #[test]
    fn agents_create_rename_recolor_and_delete_labels() {
        let store = store();
        // Without a color, the first one the project's labels (red, pink) don't use.
        let docs = run(&store, "create_label", json!({ "project": "WEB", "name": "Docs" })).unwrap();
        assert_eq!(docs, json!({ "project": "WEB", "name": "Docs", "color": "indigo" }));
        let urgent =
            run(&store, "create_label", json!({ "project": "web", "name": " Urgent ", "color": "Orange" })).unwrap();
        assert_eq!(urgent["name"], "Urgent");
        assert_eq!(urgent["color"], "orange");

        // Names are unique in a project, any case; colors come from the app's palette.
        let taken = run(&store, "create_label", json!({ "project": "WEB", "name": "bug" })).unwrap_err();
        assert!(taken.to_string().contains("already has a label 'Bug'"), "{taken}");
        let color =
            run(&store, "create_label", json!({ "project": "WEB", "name": "Ops", "color": "neon" })).unwrap_err();
        assert!(color.to_string().contains("indigo, blue"), "{color}");
        assert!(run(&store, "create_label", json!({ "project": "WEB", "name": "  " })).is_err());

        // A new label can be given right away; a rename shows on the work item.
        run(&store, "create_task", json!({ "project": "WEB", "title": "Write the guide", "labels": ["docs", "Bug"] }))
            .unwrap();
        let renamed =
            run(&store, "update_label", json!({ "project": "WEB", "label": "docs", "name": "Documentation" })).unwrap();
        assert_eq!(renamed, json!({ "project": "WEB", "name": "Documentation", "color": "indigo" }));
        assert_eq!(
            run(&store, "get_task", json!({ "id": "WEB-1" })).unwrap()["labels"],
            json!(["Bug", "Documentation"])
        );
        let recolored =
            run(&store, "update_label", json!({ "project": "WEB", "label": "Bug", "color": "grey" })).unwrap();
        assert_eq!(recolored, json!({ "project": "WEB", "name": "Bug", "color": "gray" }));
        // Changing only the case of its own name is fine; taking another's is not.
        assert!(run(&store, "update_label", json!({ "project": "WEB", "label": "Bug", "name": "BUG" })).is_ok());
        assert!(run(&store, "update_label", json!({ "project": "WEB", "label": "BUG", "name": "design" })).is_err());
        let missing =
            run(&store, "update_label", json!({ "project": "WEB", "label": "Nope", "name": "X" })).unwrap_err();
        assert!(missing.to_string().contains("Labels: BUG, Design, Documentation, Urgent"), "{missing}");

        // Deleting takes it off the work item.
        let deleted = run(&store, "delete_label", json!({ "project": "WEB", "label": "documentation" })).unwrap();
        assert_eq!(deleted, json!({ "project": "WEB", "deleted_label": "Documentation" }));
        assert_eq!(run(&store, "get_task", json!({ "id": "WEB-1" })).unwrap()["labels"], json!(["BUG"]));
        let labels = run(&store, "list_projects", json!({})).unwrap()[0]["labels"].clone();
        assert_eq!(labels, json!(["BUG", "Design", "Urgent"]));
    }

    #[test]
    fn mcp_lists_tools_and_answers_calls() {
        let store = store();
        let init = handle_mcp(&store, &json!({ "jsonrpc": "2.0", "id": 1, "method": "initialize", "params": { "protocolVersion": "2025-06-18" } })).unwrap();
        assert_eq!(init["result"]["serverInfo"]["name"], "openboard");
        assert!(init["result"]["instructions"].as_str().unwrap().contains("WEB-12"));
        assert!(handle_mcp(&store, &json!({ "jsonrpc": "2.0", "method": "notifications/initialized" })).is_none());

        let list = handle_mcp(&store, &json!({ "jsonrpc": "2.0", "id": 2, "method": "tools/list" })).unwrap();
        let names: Vec<&str> =
            list["result"]["tools"].as_array().unwrap().iter().filter_map(|t| t["name"].as_str()).collect();
        assert_eq!(
            names,
            [
                "list_projects",
                "list_tasks",
                "get_task",
                "search_tasks",
                "create_task",
                "update_task",
                "archive_task",
                "restore_task",
                "create_label",
                "update_label"
            ]
        );

        let created = handle_mcp(
            &store,
            &json!({ "jsonrpc": "2.0", "id": 3, "method": "tools/call",
            "params": { "name": "create_task", "arguments": { "project": "WEB", "title": "From MCP" } } }),
        )
        .unwrap();
        assert_eq!(created["result"]["isError"], false);
        assert!(created["result"]["content"][0]["text"].as_str().unwrap().contains("WEB-1"));

        let refused = handle_mcp(
            &store,
            &json!({ "jsonrpc": "2.0", "id": 4, "method": "tools/call",
            "params": { "name": "delete_task", "arguments": { "id": "WEB-1" } } }),
        )
        .unwrap();
        assert_eq!(refused["result"]["isError"], true);
        let bad = handle_mcp(
            &store,
            &json!({ "jsonrpc": "2.0", "id": 5, "method": "tools/call",
            "params": { "name": "update_task", "arguments": { "id": "WEB-1", "priority": "huge" } } }),
        )
        .unwrap();
        assert_eq!(bad["result"]["isError"], true);
        let unknown = handle_mcp(&store, &json!({ "jsonrpc": "2.0", "id": 6, "method": "resources/list" })).unwrap();
        assert_eq!(unknown["error"]["code"], -32601);
    }
}
