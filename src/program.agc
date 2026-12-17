## The Elm loop on a terminal: `loop.agc` with a backend of the terminal. `update` and `view` are pure; `program` alone
## draws, reads the terminal (a backend) and sets its modes.

import Bd from "backend"
import Ev from "event"
import Gr from "grid"
import Lp from "loop"
import St from "style"
import Tm from "terminal"
import View from "view"

export Lp.Cmd
export Lp.Step

## What `program` listens to while `subscriptions` gives it. It is `Loop.Sub` with the terminal's events: an alias
## would not give `Sub.Tick` and `Sub.Events` to other files.
enum Sub[Msg]
  ## The message every so many milliseconds (10 or more; a shorter period counts as 10).
  Tick(Int, Msg)
  ## Each terminal event (keys, mouse, paste, resize) as a message.
  Events(Fn[Ev.Event, Msg])
end

## A program: the first model, how a message changes it, what it shows and what it listens to, the commands to
## run at the start, where the terminal cursor shows (no `cursor`, or one that gives none, hides it), and the
## terminal modes: how Escape is read, whether mouse events come, and how colors are sent.
struct App[M, Msg]
  model: M
  update: Fn[M, Msg, Lp.Step[M, Msg]]
  view: Fn[M, View.Node]
  subscriptions: Fn[M, List[Sub[Msg]]]
  cmds: List[Lp.Cmd[Msg]] = []
  cursor: Optional[Fn[M, Optional[Bd.Cursor]]] = none
  input: Ev.InputMode = Ev.InputMode.Esc
  mouse: Bool = false
  output: St.OutputMode = St.OutputMode.Normal
end

## Opens the terminal, runs `app` on it with `program` and closes it. Gives the last model, or the error once the
## terminal is restored.
def run[M, Msg](app: App[M, Msg]) -> Result[M] = Tm.open(->(screen) { program(Tm.backend(screen), app) })

## Runs `app` on a terminal backend until a command is `Cmd.Quit`, and gives the last model. After the messages that
## came together it draws `view(model)`. Gives an error when the terminal fails or `update`, `view`,
## `subscriptions` or a `Cmd.Run` function stops with a runtime error. A key typed after the quit may be lost. The
## terminal gets back the modes it had before.
def program[M, Msg](backend: Bd.Backend, app: App[M, Msg]) -> Result[M]
  restore = try backend.set_modes.call(Bd.Modes(input: app.input, mouse: app.mouse, output: app.output))
  result = Lp.program(terminal(backend), looped(app))
  restored = restore.call()
  return result if not result.ok?

  try restored
  result
end

private

# What one frame needs: the tree, and where the cursor shows.
struct Frame
  node: View.Node
  cursor: Optional[Optional[Bd.Cursor]]
end

# The grid the terminal shows is what `draw` keeps between frames, and a resize makes it wrong.
def terminal(backend: Bd.Backend) -> Lp.Backend[Frame, Ev.Event, Gr.Grid]
  Lp.Backend(
    draw: ->(frame: Frame, last: Optional[Gr.Grid]) { Bd.render(backend, frame.node, last, frame.cursor) },
    next_event: backend.next_event,
    invalidates: some(&resize?),
    suspend: some(-> { given_away(backend) }),
  )
end

def looped[M, Msg](app: App[M, Msg]) -> Lp.App[M, Msg, Frame, Ev.Event]
  Lp.App(
    model: app.model,
    update: app.update,
    view: ->(model: M) { Frame(node: app.view.call(model), cursor: cursor_of(app, model)) },
    subscriptions: ->(model: M) { app.subscriptions.call(model).map { |sub| listened(sub) } },
    cmds: app.cmds,
  )
end

def cursor_of[M, Msg](app: App[M, Msg], model: M) -> Optional[Optional[Bd.Cursor]]
  app.cursor.map { |place| place.call(model) }
end

def listened[Msg](sub: Sub[Msg]) -> Lp.Sub[Msg, Ev.Event]
  case sub
    Sub.Tick(ms, msg) -> Lp.Sub.Tick(ms, msg)
    Sub.Events(message) -> Lp.Sub.Events(message)
  end
end

def resize?(event: Ev.Event) -> Bool
  case event
    Ev.Event.Resize(_, _) -> true
    Ev.Event.Key(_, _), Ev.Event.Char(_, _), Ev.Event.Mouse(_, _, _, _), Ev.Event.Paste(_) -> false
  end
end

# The terminal is given back, and the function that takes it again gives a `Resize` when the size changed meanwhile.
def given_away(backend: Bd.Backend) -> Result[Fn[Result[List[Ev.Event]]]]
  width = backend.width.call()
  height = backend.height.call()
  try backend.suspend.call()
  ok(-> { resumed(backend, width, height) })
end

def resumed(backend: Bd.Backend, width: Int, height: Int) -> Result[List[Ev.Event]]
  try backend.resume.call()
  return ok([]) if backend.width.call() == width and backend.height.call() == height

  ok([Ev.Event.Resize(backend.width.call(), backend.height.call())])
end
