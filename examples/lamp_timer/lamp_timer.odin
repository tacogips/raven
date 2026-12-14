package lamp_timer

// A lamp with a countdown: pressing the button while it is off lights it for
// LIGHT_TICKS ticks, then it cools down for COOL_TICKS ticks before it can be
// lit again.
//
// This is the narrow-integer companion of the gate controller. TLC can only
// represent integers below 2^31, so a model that is checked with TLC must not
// need a range check wider than that; every field here is a u8. It shows the
// whole Odin -> Quint -> TLC path, including a re-extracted mutant that TLC
// refutes.
//
// Compile natively with `-custom-attribute:raven_checked,raven_wrap`.

Mode :: enum u8 {
    Off,
    On,
    Cooling,
}

Button :: enum u8 {
    Press,
    Tick,
}

LIGHT_TICKS :: 3
COOL_TICKS :: 2
MAX_USES :: u8(5)

State :: struct {
    mode: Mode,
    left: u8, // ticks until the current phase ends
    uses: u8, // number of times the lamp was lit (saturating)
}

init :: proc(s: ^State) {
    s^ = State{}
}

// Handle one button event; reports whether it had an effect.
@(raven_checked)
step :: proc(s: ^State, ev: Button) -> bool {
    switch s.mode {
    case .Off:
        if ev == .Press {
            s.mode = .On
            s.left = LIGHT_TICKS
            if s.uses < MAX_USES {
                s.uses += 1
            }
            return true
        }
        return false
    case .On:
        if ev == .Tick {
            s.left -= 1
            if s.left == 0 {
                s.mode = .Cooling
                s.left = COOL_TICKS
            }
            return true
        }
        return false
    case .Cooling:
        if ev == .Tick {
            s.left -= 1
            if s.left == 0 {
                s.mode = .Off
            }
            return true
        }
        return false
    }
    return false
}
