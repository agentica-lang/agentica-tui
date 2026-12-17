import Loop from "../src/loop"

WAIT_MS = 5000
WAITING = 1000

# A UI that is not a terminal: the view is a String, an event is a touch (an Int), and what `draw` keeps is the number
# of frames drawn. The frames, the calls of `next_event` and the touches are channels the test reads and writes.
struct Ui
  touches: Channel[Int]
  frames: Channel[String]
  reads: Channel[Bool]
end

enum Msg
  Touch(Int)
  Tick
  Done
end

def main() -> Void
  Test.run([
    Test.test("touches reach update, each frame gets the last state, and nothing is drawn or updated after a quit") do
      ui = new_ui()
      runner = Task.spawn do Loop.program(backend(ui), app()) end
      try framed(ui, "total 0/1")
      try sent(ui, [5])
      try framed(ui, "total 5/2")
      try sent(ui, [0, 7])
      try Test.eq(Task.await(runner), ok(5))
      try Test.eq(drained(ui.frames), [])
      reader_stopped(ui)
    end,
    Test.test("a tick and a command give their messages") do
      ui = new_ui()
      try Test.eq(Loop.program(backend(ui), app(subs: [Loop.Sub.Tick(10, Msg.Tick)])), ok(3))
      Test.eq(Loop.program(backend(ui), app(cmds: [Loop.Cmd.Run(-> { Msg.Done })])), ok(100))
    end,
    Test.test("a suspend waits for the function, and the events the backend gives back come with its message") do
      ui = new_ui()
      cmds = [Loop.Cmd.Suspend(-> { Msg.Done })]
      try Test.eq(Loop.program(backend(ui), app(cmds: cmds)), ok(100))
      away = backend(ui).with(suspend: some(-> { given_away(ui) }))
      try Test.eq(Loop.program(away, app(cmds: cmds)), ok(107))
      Test.eq(drained(ui.frames), ["total 0/1", "away", "back", "total 0/1"])
    end,
    Test.test("a crash in update, a failing draw and a failing next_event end the loop and stop the reader") do
      ui = new_ui()
      try sent(ui, [-1])
      crashed = Loop.program(backend(ui), app())
      try Test.assert(not crashed.ok?, "a crash in update is an error")
      try reader_stopped(ui)
      try Test.eq(Loop.program(backend(ui).with(draw: &failed_draw), app()), error("draw failed"))
      try reader_stopped(ui)
      try Test.eq(Loop.program(backend(ui).with(next_event: &failed_read), app()), error("gone"))
      reader_stopped(ui)
    end,
    Test.test("a crash in view is an error") do
      ui = new_ui()
      crash = ->(_sum: Int) { crashing_view() }
      result = Loop.program(backend(ui), app().with(view: crash))
      try Test.assert(not result.ok?, "a crash in view is an error")
      reader_stopped(ui)
    end,
    Test.test("events that wait together are drawn together") do
      ui = new_ui()
      try sent(ui, (1..WAITING).to_a.map { |_n| 1 } + [0])
      try Test.eq(Loop.program(backend(ui), app()), ok(WAITING))
      frames = drained(ui.frames)
      Test.assert(frames.size < 20, "#{frames.size} frames: #{frames}")
    end,
  ])
end

def update(sum: Int, msg: Msg) -> Loop.Step[Int, Msg]
  case msg
    Msg.Touch(0) -> Loop.Step(model: sum, cmds: [Loop.Cmd.Quit])
    Msg.Touch(-1) -> Loop.Step(model: crashed(sum))
    Msg.Touch(n) -> Loop.Step(model: sum + n)
    Msg.Tick if sum == 2 -> Loop.Step(model: 3, cmds: [Loop.Cmd.Quit])
    Msg.Tick -> Loop.Step(model: sum + 1)
    Msg.Done -> Loop.Step(model: sum + 100, cmds: [Loop.Cmd.Quit])
  end
end

def crashed(sum: Int) -> Int
  empty: List[Int] = []
  # Past the end: RUNTIME-INDEX-OUT-OF-RANGE.
  sum + empty[0]
end

def crashing_view() -> String
  empty: List[String] = []
  empty[0]
end

# Counts the touches and the ticks: a touch of 0 quits, the third tick quits, and Done adds 100 and quits.
def app(subs: List[Loop.Sub[Msg, Int]] = [], cmds: List[Loop.Cmd[Msg]] = []) -> Loop.App[Int, Msg, String, Int]
  Loop.App(
    model: 0,
    update: &update,
    view: ->(sum: Int) { "total #{sum}" },
    subscriptions: ->(_sum: Int) { [Loop.Sub.Events(->(touch: Int) { Msg.Touch(touch) })] + subs },
    cmds: cmds,
  )
end

def new_ui() -> Ui = Ui(touches: Channel.new(2048), frames: Channel.new(2048), reads: Channel.new(65_536))

def backend(ui: Ui) -> Loop.Backend[String, Int, Int]
  Loop.Backend(
    draw: ->(view: String, last: Optional[Int]) { drawn(ui, view, last) },
    next_event: ->(ms: Int) { read(ui, ms) },
  )
end

def drawn(ui: Ui, view: String, last: Optional[Int]) -> Result[Int]
  frame = last.unwrap_or(0) + 1
  _ = ui.frames.send("#{view}/#{frame}", 0)
  ok(frame)
end

def read(ui: Ui, ms: Int) -> Result[Optional[Int]]
  _ = ui.reads.send(true, 0)
  got = ui.touches.recv(ms)
  return ok(some(got.unwrap!)) if got.ok?

  ok(none)
end

def failed_draw(_view: String, _last: Optional[Int]) -> Result[Int] = error("draw failed")

def failed_read(_ms: Int) -> Result[Optional[Int]] = error("gone")

def given_away(ui: Ui) -> Result[Fn[Result[List[Int]]]]
  _ = ui.frames.send("away", 0)
  ok(
    -> {
      _ = ui.frames.send("back", 0)
      ok([7])
    },
  )
end

def sent(ui: Ui, touches: List[Int]) -> Result[Void]
  for touch in touches
    try ui.touches.send(touch, WAIT_MS)
  end

  ok()
end

# Waits for a frame; the ones before it are dropped.
def framed(ui: Ui, frame: String) -> Result[Void]
  got = try ui.frames.recv(WAIT_MS)
  return ok() if got == frame

  framed(ui, frame)
end

def drained[T](channel: Channel[T]) -> List[T]
  out: List[T] = []
  got = channel.recv(0)
  while got.ok?
    out = out.push(got.unwrap!)
    got = channel.recv(0)
  end

  out
end

# The reader makes a call at least every 50 ms until the loop stops it.
def reader_stopped(ui: Ui) -> Result[Void]
  _ = drained(ui.reads)
  Task.sleep(150)
  Test.eq(drained(ui.reads), [])
end
