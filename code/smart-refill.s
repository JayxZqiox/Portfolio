; =====================================================================
;  Water Vending Machine Refill Automation System - ASSEMBLY LOGIC
;  Arduino Uno (ATmega328P, 16 MHz)
;
;  PINS
;   D2  (PD2) Button 1 - EMERGENCY STOP / RESUME
;   D3  (PD3) Button 2 - supply check + manual refill
;   D4  (PD4) Buzzer                      D5  (PD5) Red LED
;   D6  (PD6) Yellow LED                  D7  (PD7) Blue LED
;   D8  (PB0) Ultrasonic 1 TRIG (main)    D9  (PB1) Ultrasonic 1 ECHO
;   D10 (PB2) Ultrasonic 2 TRIG (supply)  D11 (PB3) Ultrasonic 2 ECHO
;   D12 (PB4) Relay IN, pump (active LOW)
;   A1  (PC1) Coin signal                 A3  (PC3) TIP120 base, valve
;   A2  (PC2) Transistor base, coin selector POWER (HIGH = coins accepted)
;
;  Register use: routines may change r18-r27, r30, r31 (same as C).
;  r16/r17 are saved by vend_loop. r1 is always kept at 0.
; =====================================================================

#include <avr/io.h>

#define IO(x)  _SFR_IO_ADDR(x)
#define MEM(x) _SFR_MEM_ADDR(x)

; ---------- Sensor distances in mm (cm x 10). MEASURE AND CHANGE ----------
.equ MAIN_EMPTY_MM,   85      ; main tank empty
.equ MAIN_FULL_MM,    35      ; main tank full
.equ SUPPLY_EMPTY_MM, 130     ; supply empty
.equ SUPPLY_FULL_MM,  50      ; supply full

; ---------- Levels (%) ----------
.equ LEVEL_REFILL, 20         ; below 20%: auto refill
.equ LEVEL_RED,    20         ; below 20%: red LED, coin slot OFF, alarm
.equ LEVEL_YELLOW, 30         ; 20-30%: yellow LED, 30-100%: blue LED
.equ LEVEL_FULL,   95         ; pump stops at 95%
.equ MANUAL_MAX,   70         ; Button 2: no manual refill at 70% or more
.equ SUPPLY_MIN,   15         ; supply below 10% = empty
.equ MARGIN,        5         ; once LOW, tank must reach 20+5 = 25% to be OK

; ---------- Times (ms) ----------
.equ DISPENSE_1,   6000       ; 1 peso
.equ DISPENSE_5,   9000       ; 5 pesos
.equ EXTRA_PCT,    0          ; extra time for a low tank (0 = fixed 6 s / 9 s)
.equ STEP_1, DISPENSE_1/100   ; (used by add_extra)
.equ STEP_5, DISPENSE_5/100
.equ PUMP_TIMEOUT, 60000
.equ REFILL_DELAY, 5000       ; auto refill waits 5 s (countdown) first
.equ REFILL_DELAY_S, 5        ; same time in seconds (for the LCD)
.equ COIN_GAP,     500        ; no pulse for 500 ms = coin finished
.equ READ_EVERY,   300        ; read sensors every 300 ms
.equ ALARM_ON,     20000      ; low water alarm: beep for 20 s ...
.equ ALARM_OFF,    20000      ; ... then quiet for 20 s, and repeat
.equ COIN_SETTLE,  1500       ; ignore coin pulses 1.5 s after selector ON

; ---------- LCD message codes (same numbers as in the .ino) ----------
.equ MSG_1PESO,      1
.equ MSG_5PESO,      2
.equ MSG_REFUSED,    3
.equ MSG_FULL,       5
.equ MSG_SUPPLY_OK,  6
.equ MSG_SUPPLY_LOW, 7
.equ MSG_REFILLING,  8
.equ MSG_DONE,       9
.equ MSG_TIMEOUT,   10
.equ MSG_EMPTY,     11
.equ MSG_STOPPED,   12
.equ MSG_RESUMED,   13
.equ MSG_MANUAL,    14
.equ MSG_COUNTDOWN, 15
.equ MSG_COIN_OFF,  16
.equ MSG_COIN_ON,   17

; =====================================================================
;  Variables (SRAM)
; =====================================================================
        .section .bss
coin_pulses:    .space 1       ; counted by the interrupt
seen_pulses:    .space 1
last_pulse:     .space 2       ; millis (low 16 bits) of the last pulse
main_pct:       .space 1
supply_pct:     .space 1
main_mm:        .space 2
supply_mm:      .space 2
pumping:        .space 1       ; 1 = auto refill running
pump_start:     .space 2
refill_blocked: .space 1       ; 1 after a 30 s timeout
supply_alerted: .space 1       ; 1 after the 5 beeps (no repeat)
last_read:      .space 2
last_btn:       .space 1       ; last PIND value (buttons)
stopped:        .space 1       ; 1 = emergency STOP is on
low_alerted:    .space 1       ; 1 = tank is RED, alarm running
alarm_on:       .space 1       ; 1 = beeping part, 0 = quiet part
alarm_start:    .space 2       ; when the current part started
refill_wait:    .space 1       ; 1 = countdown before auto refill
wait_start:     .space 2
last_cd:        .space 1       ; last countdown number shown
coin_power:     .space 1       ; 1 = coin selector has power
coin_on_time:   .space 2       ; when the selector was turned ON

        .section .text

; =====================================================================
;  Coin interrupt: pin change on A1 (PCINT9 -> PCINT1 vector)
;  Counts every falling edge (each pulse from the coin selector)
; =====================================================================
        .global __vector_4
__vector_4:
        push r24
        in   r24, IO(SREG)
        push r24
        sbic IO(PINC), 1          ; count only when A1 went LOW
        rjmp isr_done
        lds  r24, coin_pulses
        inc  r24
        sts  coin_pulses, r24
isr_done:
        pop  r24
        out  IO(SREG), r24
        pop  r24
        reti

; =====================================================================
;  delay_ms: wait r25:r24 milliseconds (16 MHz, 4 cycles x 4000 = 1 ms)
; =====================================================================
delay_ms:
        cp   r24, r1
        cpc  r25, r1
        breq dm_done
        ldi  r26, lo8(4000)
        ldi  r27, hi8(4000)
dm_inner:
        sbiw r26, 1
        brne dm_inner
        sbiw r24, 1
        rjmp delay_ms
dm_done:
        ret

; =====================================================================
;  now16: r25:r24 = millis() (low 16 bits)
; =====================================================================
now16:
        call millis               ; result in r25:r24:r23:r22
        movw r24, r22
        ret

; =====================================================================
;  beep: beep r24 times (150 ms on, 150 ms off)
; =====================================================================
beep:
        push r16
        mov  r16, r24
beep_loop:
        tst  r16
        breq beep_done
        sbi  IO(PORTD), 4
        ldi  r24, 150
        clr  r25
        rcall delay_ms
        cbi  IO(PORTD), 4
        ldi  r24, 150
        clr  r25
        rcall delay_ms
        dec  r16
        rjmp beep_loop
beep_done:
        pop  r16
        ret

; =====================================================================
;  Pump (relay is active LOW)
; =====================================================================
pump_on:
        cbi  IO(PORTB), 4
        ret
pump_off:
        sbi  IO(PORTB), 4
        ret

; =====================================================================
;  div16: r25:r24 = r25:r24 / r23:r22   (remainder in r27:r26)
; =====================================================================
div16:
        clr  r26
        clr  r27
        ldi  r21, 16
d16_loop:
        lsl  r24
        rol  r25
        rol  r26
        rol  r27
        cp   r26, r22
        cpc  r27, r23
        brlo d16_skip
        sub  r26, r22
        sbc  r27, r23
        ori  r24, 1
d16_skip:
        dec  r21
        brne d16_loop
        ret

; =====================================================================
;  mul100: r25:r24 = r25:r24 x 100
; =====================================================================
mul100:
        ldi  r18, 100
        mul  r24, r18
        movw r20, r0
        mul  r25, r18
        add  r21, r0
        clr  r1
        movw r24, r20
        ret

; =====================================================================
;  read_mm: one ultrasonic reading on PORTB
;  in:  r24 = TRIG bit mask, r22 = ECHO bit mask
;  out: r25:r24 = distance in mm, or 0xFFFF if no echo
; =====================================================================
read_mm:
        mov  r19, r24             ; TRIG mask
        mov  r20, r24
        com  r20                  ; ~TRIG mask
        in   r18, IO(PORTB)
        and  r18, r20
        out  IO(PORTB), r18       ; TRIG LOW
        ldi  r21, 11              ; ~2 us
rm_d1:  dec  r21
        brne rm_d1
        or   r18, r19
        out  IO(PORTB), r18       ; TRIG HIGH
        ldi  r21, 53              ; ~10 us
rm_d2:  dec  r21
        brne rm_d2
        and  r18, r20
        out  IO(PORTB), r18       ; TRIG LOW

        clr  r26                  ; wait for ECHO to go HIGH (with timeout)
        clr  r27
rm_wait:
        in   r21, IO(PINB)
        and  r21, r22
        brne rm_high
        adiw r26, 1
        brne rm_wait
        rjmp rm_none

rm_high:
        clr  r24                  ; count while ECHO is HIGH
        clr  r25
rm_count:                         ; 8 cycles = 0.5 us per count
        adiw r24, 1               ; 2
        brcs rm_none              ; 1  (overflow = too far / no echo)
        nop                       ; 1
        in   r21, IO(PINB)        ; 1
        and  r21, r22             ; 1
        brne rm_count             ; 2

        ldi  r22, 12              ; mm = count / 12
        clr  r23
        rcall div16
        ret
rm_none:
        ldi  r24, 0xFF
        ldi  r25, 0xFF
        ret

; =====================================================================
;  read_med: 3 readings, keep the middle one (removes jumpy readings)
;  in:  r24 = TRIG mask, r22 = ECHO mask   out: r25:r24 = mm
; =====================================================================
read_med:
        push r12
        push r13
        push r14
        push r15
        push r16
        push r17
        mov  r12, r24
        mov  r13, r22
        rcall read_mm             ; reading A
        movw r14, r24
        ldi  r24, 10
        clr  r25
        rcall delay_ms
        mov  r24, r12
        mov  r22, r13
        rcall read_mm             ; reading B
        movw r16, r24
        ldi  r24, 10
        clr  r25
        rcall delay_ms
        mov  r24, r12
        mov  r22, r13
        rcall read_mm             ; reading C (in r25:r24)
        cp   r16, r14             ; make A <= B
        cpc  r17, r15
        brsh md_1
        movw r18, r14
        movw r14, r16
        movw r16, r18
md_1:
        cp   r24, r16             ; min(B, C)
        cpc  r25, r17
        brlo md_2
        movw r24, r16
md_2:
        cp   r24, r14             ; middle = max(A, min(B, C))
        cpc  r25, r15
        brsh md_3
        movw r24, r14
md_3:
        pop  r17
        pop  r16
        pop  r15
        pop  r14
        pop  r13
        pop  r12
        ret

; =====================================================================
;  to_percent: r24 = level in %
;  in: r25:r24 = mm, r23:r22 = empty mm, r21:r20 = full mm
; =====================================================================
to_percent:
        cp   r24, r22             ; mm >= empty -> 0 %
        cpc  r25, r23
        brlo tp_1
        clr  r24
        ret
tp_1:
        cp   r20, r24             ; mm <= full -> 100 %
        cpc  r21, r25
        brlo tp_2
        ldi  r24, 100
        ret
tp_2:
        movw r18, r22             ; (empty - mm)
        sub  r18, r24
        sbc  r19, r25
        sub  r22, r20             ; (empty - full)
        sbc  r23, r21
        movw r24, r18
        rcall mul100              ; (empty - mm) x 100
        rcall div16               ; / (empty - full)
        ret

; =====================================================================
;  read_levels: reads both sensors, updates main_pct and supply_pct
;  (a bad reading keeps the last value)
; =====================================================================
read_levels:
        ldi  r24, (1 << 0)        ; TRIG1 = PB0
        ldi  r22, (1 << 1)        ; ECHO1 = PB1
        rcall read_med
        ldi  r18, 0xFF
        cpi  r24, 0xFF
        cpc  r25, r18
        breq rl_supply
        sts  main_mm, r24
        sts  main_mm+1, r25
        ldi  r22, lo8(MAIN_EMPTY_MM)
        ldi  r23, hi8(MAIN_EMPTY_MM)
        ldi  r20, lo8(MAIN_FULL_MM)
        ldi  r21, hi8(MAIN_FULL_MM)
        rcall to_percent
        sts  main_pct, r24

rl_supply:
        ldi  r24, 10              ; let the echo die out
        clr  r25
        rcall delay_ms
        ldi  r24, (1 << 2)        ; TRIG2 = PB2
        ldi  r22, (1 << 3)        ; ECHO2 = PB3
        rcall read_med
        ldi  r18, 0xFF
        cpi  r24, 0xFF
        cpc  r25, r18
        breq rl_print
        sts  supply_mm, r24
        sts  supply_mm+1, r25
        ldi  r22, lo8(SUPPLY_EMPTY_MM)
        ldi  r23, hi8(SUPPLY_EMPTY_MM)
        ldi  r20, lo8(SUPPLY_FULL_MM)
        ldi  r21, hi8(SUPPLY_FULL_MM)
        rcall to_percent
        sts  supply_pct, r24

rl_print:                         ; debug_levels(mainMm, supplyMm, mainPct, supplyPct)
        lds  r24, main_mm
        lds  r25, main_mm+1
        lds  r22, supply_mm
        lds  r23, supply_mm+1
        lds  r20, main_pct
        lds  r18, supply_pct
        call debug_levels
        ret

; =====================================================================
;  update_leds: red 0-20 %, yellow 20-30 %, blue 30-100 %
; =====================================================================
update_leds:
        lds  r18, main_pct
        cbi  IO(PORTD), 5
        cbi  IO(PORTD), 6
        cbi  IO(PORTD), 7
        cpi  r18, LEVEL_RED
        brsh ul_1
        sbi  IO(PORTD), 5         ; red
        ret
ul_1:
        cpi  r18, LEVEL_YELLOW
        brsh ul_2
        sbi  IO(PORTD), 6         ; yellow
        ret
ul_2:
        sbi  IO(PORTD), 7         ; blue
        ret

; =====================================================================
;  handle_coin: 1 pulse = 1 peso (2 s), 5 pulses = 5 pesos (5 s)
; =====================================================================
handle_coin:
        lds  r18, coin_power      ; selector OFF: no coins can count
        tst  r18
        breq hc_clear
        rcall now16               ; just turned ON: ignore start-up pulses
        lds  r18, coin_on_time
        lds  r19, coin_on_time+1
        sub  r24, r18
        sbc  r25, r19
        ldi  r18, hi8(COIN_SETTLE)
        cpi  r24, lo8(COIN_SETTLE)
        cpc  r25, r18
        brsh hc_go
hc_clear:
        cli
        sts  coin_pulses, r1
        sei
        sts  seen_pulses, r1
        ret
hc_go:
        lds  r18, coin_pulses
        lds  r19, seen_pulses
        cp   r18, r19
        breq hc_check
        sts  seen_pulses, r18     ; new pulse: remember the time
        rcall now16
        sts  last_pulse, r24
        sts  last_pulse+1, r25
        ret
hc_check:
        tst  r18
        brne hc_have              ; coin pulses waiting?
hc_none:
        ret                       ; no coin
hc_have:
        rcall now16               ; wait until no pulse for 500 ms
        lds  r18, last_pulse
        lds  r19, last_pulse+1
        sub  r24, r18
        sbc  r25, r19
        ldi  r18, hi8(COIN_GAP)
        cpi  r24, lo8(COIN_GAP)
        cpc  r25, r18
        brlo hc_none

        cli                       ; take the pulse count
        lds  r16, coin_pulses
        clr  r18
        sts  coin_pulses, r18
        sei
        sts  seen_pulses, r18

        rcall read_levels
        lds  r18, main_pct
        cpi  r18, LEVEL_RED
        brsh hc_ok
        ldi  r24, MSG_REFUSED     ; tank below 20 %: refuse
        clr  r22
        call lcd_msg
        ldi  r24, 2
        rcall beep
        ret

hc_ok:
        cpi  r16, 3               ; 3 or more pulses = 5 pesos
        brsh hc_five
        ldi  r24, MSG_1PESO
        clr  r22
        call lcd_msg
        sbi  IO(PORTC), 3         ; valve OPEN
        ldi  r24, STEP_1          ; extra time for a low tank
        rcall add_extra           ; r21:r20 = extra ms
        ldi  r24, lo8(DISPENSE_1)
        ldi  r25, hi8(DISPENSE_1)
        add  r24, r20             ; time = base + extra
        adc  r25, r21
        rcall stop_wait
        rjmp hc_close
hc_five:
        ldi  r24, MSG_5PESO
        clr  r22
        call lcd_msg
        sbi  IO(PORTC), 3         ; valve OPEN
        ldi  r24, STEP_5          ; extra time for a low tank
        rcall add_extra           ; r21:r20 = extra ms
        ldi  r24, lo8(DISPENSE_5)
        ldi  r25, hi8(DISPENSE_5)
        add  r24, r20             ; time = base + extra
        adc  r25, r21
        rcall stop_wait
hc_close:
        cbi  IO(PORTC), 3         ; valve CLOSED
        tst  r24                  ; Button 1 pressed while dispensing?
        breq hc_beep
        lds  r18, last_btn        ; button is held now: remember it as LOW
        andi r18, ~(1 << 2)
        sts  last_btn, r18
        rcall enter_stop
        ret
hc_beep:
        ldi  r24, 1
        rcall beep
hc_ret:
        ret

; =====================================================================
;  add_extra: more valve time when the tank is low (weaker flow)
;  extra = (base/100) x (100 - level%) / 100 x EXTRA_PCT
;     tank 100 % -> +0 %      tank 50 % -> +25 %     tank 20 % -> +40 %
;  in:  r24 = base/100    out: r21:r20 = extra ms
; =====================================================================
add_extra:
        lds  r18, main_pct
        ldi  r19, 100
        sub  r19, r18             ; r19 = 100 - level
        mul  r24, r19             ; r1:r0 = (base/100) x (100 - level)
        movw r24, r0
        clr  r1
        ldi  r22, 100             ; / 100
        clr  r23
        rcall div16               ; r24 = result
        ldi  r18, EXTRA_PCT
        mul  r24, r18             ; x EXTRA_PCT
        movw r20, r0
        clr  r1
        ret

; =====================================================================
;  stop_wait: wait r25:r24 ms in 10 ms steps, watching Button 1
;  out: r24 = 1 if Button 1 was pressed (stop!), 0 if the time ran out
; =====================================================================
stop_wait:
        push r16
        push r17
        movw r16, r24
sw_loop:
        cpi  r16, 10
        cpc  r17, r1
        brlo sw_done
        sbis IO(PIND), 2          ; Button 1 LOW = pressed
        rjmp sw_stop
        ldi  r24, 10
        clr  r25
        rcall delay_ms
        subi r16, 10
        sbc  r17, r1
        rjmp sw_loop
sw_stop:
        ldi  r24, 1
        rjmp sw_ret
sw_done:
        clr  r24
sw_ret:
        pop  r17
        pop  r16
        ret

; =====================================================================
;  Buttons (pressed = LOW, INPUT_PULLUP)
; =====================================================================
handle_buttons:
        in   r16, IO(PIND)        ; now
        lds  r17, last_btn        ; before
        sts  last_btn, r16

        sbrs r17, 2               ; Button 1: was HIGH ...
        rjmp hb_b2
        sbrc r16, 2               ; ... and is LOW now
        rjmp hb_b2
        rcall button1
hb_b2:
        sbrs r17, 3               ; Button 2: was HIGH ...
        rjmp hb_done
        sbrc r16, 3               ; ... and is LOW now
        rjmp hb_done
        rcall button2
hb_done:
        ret

; Button 1: EMERGENCY STOP, press again to RESUME
button1:
        lds  r18, stopped
        tst  r18
        brne b1_resume
        rcall enter_stop
        ret
b1_resume:
        sts  stopped, r1
        cli                       ; forget coins inserted while stopped
        sts  coin_pulses, r1
        sei
        sts  seen_pulses, r1
        ldi  r24, MSG_RESUMED
        clr  r22
        call lcd_msg
        ldi  r24, 2
        rcall beep
        rcall read_levels
        rcall update_leds
        ret

; enter_stop: pump OFF, valve CLOSED, everything blocked
enter_stop:
        rcall pump_off
        cbi  IO(PORTC), 3         ; valve CLOSED
        sts  pumping, r1
        sts  low_alerted, r1      ; reset the low water alarm
        sts  alarm_on, r1
        sts  refill_wait, r1      ; cancel a refill countdown
        cbi  IO(PORTC), 2         ; coin selector power OFF
        sts  coin_power, r1
        ldi  r18, 1
        sts  stopped, r18
        cbi  IO(PORTD), 6         ; yellow and blue off, red on
        cbi  IO(PORTD), 7
        sbi  IO(PORTD), 5
        ldi  r24, MSG_STOPPED
        clr  r22
        call lcd_msg
        sbi  IO(PORTD), 4         ; one long beep (1 s)
        ldi  r24, lo8(1000)
        ldi  r25, hi8(1000)
        rcall delay_ms
        cbi  IO(PORTD), 4
        ret

; Button 2: check the supply, then MANUAL REFILL
;   machine STOPPED    -> locked: "STOPPED / B1 = resume" + 2 beeps
;   supply below 10 %  -> "Refill supply!" + 5 beeps, no pumping
;   tank 70 % or more  -> "Tank is full" + 2 beeps, no pumping
;   otherwise          -> pump runs until 95 % (or 30 s timeout)
button2:
        ldi  r24, 50              ; debounce
        clr  r25
        rcall delay_ms
        lds  r18, stopped         ; STOPPED: Button 2 is locked
        tst  r18
        breq b2_unlocked
        ldi  r24, MSG_STOPPED     ; remind: press Button 1 to resume
        clr  r22
        call lcd_msg
        ldi  r24, 2
        rcall beep
        ret
b2_unlocked:
        rcall read_levels
        lds  r22, supply_pct
        cpi  r22, SUPPLY_MIN
        brsh b2_supply_ok
        ldi  r24, MSG_SUPPLY_LOW  ; supply empty: no refill
        call lcd_msg
        ldi  r24, 5
        rcall beep
        ret
b2_supply_ok:
        lds  r18, stopped         ; STOPPED: only show the supply
        tst  r18
        brne b2_show
        lds  r18, pumping         ; already refilling: only show
        tst  r18
        brne b2_show
        lds  r18, main_pct
        cpi  r18, MANUAL_MAX
        brlo b2_refill
        ldi  r24, MSG_FULL        ; tank full: no refill
        clr  r22
        call lcd_msg
        ldi  r24, 2
        rcall beep
        ret
b2_refill:
        sts  refill_blocked, r1   ; manual refill is allowed again
        rcall pump_on
        ldi  r18, 1
        sts  pumping, r18
        rcall now16
        sts  pump_start, r24
        sts  pump_start+1, r25
        ldi  r24, MSG_MANUAL
        lds  r22, supply_pct
        call lcd_msg
        ldi  r24, 1
        rcall beep
        ret
b2_show:
        ldi  r24, MSG_SUPPLY_OK
        lds  r22, supply_pct
        call lcd_msg
        ret

; =====================================================================
;  handle_refill: auto refill below 10 %, stop at 95 %, 30 s timeout
; =====================================================================
handle_refill:
        lds  r18, pumping
        tst  r18
        breq hr_idle

        lds  r18, supply_pct      ; --- pump is running ---
        cpi  r18, SUPPLY_MIN      ; supply ran out: stop now
        brsh hr_supply_ok
        rcall pump_off
        sts  pumping, r1
        ldi  r18, 1
        sts  supply_alerted, r18
        ldi  r24, MSG_EMPTY
        clr  r22
        call lcd_msg
        ldi  r24, 5
        rcall beep
        ret
hr_supply_ok:
        lds  r18, main_pct
        cpi  r18, LEVEL_FULL
        brlo hr_timeout
        rcall pump_off            ; reached 95 %
        clr  r18
        sts  pumping, r18
        ldi  r24, MSG_DONE
        clr  r22
        call lcd_msg
        ldi  r24, 3
        rcall beep
        ret
hr_timeout:
        rcall now16
        lds  r18, pump_start
        lds  r19, pump_start+1
        sub  r24, r18
        sbc  r25, r19
        ldi  r18, hi8(PUMP_TIMEOUT)
        cpi  r24, lo8(PUMP_TIMEOUT)
        cpc  r25, r18
        brlo hr_ret
        rcall pump_off            ; 30 s and still not full
        clr  r18
        sts  pumping, r18
        ldi  r18, 1
        sts  refill_blocked, r18
        ldi  r24, MSG_TIMEOUT
        clr  r22
        call lcd_msg
        ldi  r24, 5
        rcall beep
hr_ret:
        ret

hr_idle:                          ; --- pump is off ---
        lds  r18, main_pct
        lds  r19, supply_pct
        cpi  r18, LEVEL_YELLOW+1  ; tank above 30 %: allow refill again
        brlo hr_1
        sts  refill_blocked, r1
hr_1:
        cpi  r19, SUPPLY_MIN      ; supply OK again: allow alert again
        brlo hr_2
        sts  supply_alerted, r1
hr_2:
        cpi  r18, LEVEL_REFILL
        brlo hr_low
        lds  r20, refill_wait     ; counting down: keep going up to 15 %
        tst  r20
        breq hr_cancel            ; tank not low
        cpi  r18, LEVEL_REFILL+MARGIN
        brsh hr_cancel
hr_low:
        lds  r20, refill_blocked
        tst  r20
        brne hr_cancel
        cpi  r19, SUPPLY_MIN
        brlo hr_empty

        lds  r20, refill_wait     ; --- 5 s countdown before refill ---
        tst  r20
        brne hr_counting
        ldi  r20, 1               ; start the countdown
        sts  refill_wait, r20
        ldi  r20, 0xFF
        sts  last_cd, r20
        rcall now16
        sts  wait_start, r24
        sts  wait_start+1, r25
hr_counting:
        rcall now16               ; r25:r24 = ms since countdown start
        lds  r18, wait_start
        lds  r19, wait_start+1
        sub  r24, r18
        sbc  r25, r19
        ldi  r18, hi8(REFILL_DELAY)
        cpi  r24, lo8(REFILL_DELAY)
        cpc  r25, r18
        brsh hr_go                ; 5 s are over: start the pump
        ldi  r22, lo8(1000)       ; seconds passed = ms / 1000
        ldi  r23, hi8(1000)
        rcall div16
        ldi  r22, REFILL_DELAY_S  ; seconds left = 5 - passed
        sub  r22, r24
        lds  r18, last_cd         ; show it only when it changes
        cp   r18, r22
        breq hr_wait_ret
        sts  last_cd, r22
        ldi  r24, MSG_COUNTDOWN   ; "Refill in X s"
        call lcd_msg
hr_wait_ret:
        ret
hr_cancel:
        sts  refill_wait, r1      ; tank OK again: no countdown
        ret

hr_go:
        sts  refill_wait, r1
        rcall pump_on             ; start auto refill
        ldi  r20, 1
        sts  pumping, r20
        rcall now16
        sts  pump_start, r24
        sts  pump_start+1, r25
        ldi  r24, MSG_REFILLING
        clr  r22
        call lcd_msg
        ret
hr_empty:
        sts  refill_wait, r1
        lds  r20, supply_alerted
        tst  r20
        brne hr_wait_ret
        ldi  r20, 1
        sts  supply_alerted, r20
        ldi  r24, MSG_EMPTY
        clr  r22
        call lcd_msg
        ldi  r24, 5
        rcall beep
        ret

; =====================================================================
;  update_coin_power: called every 300 ms
;  Coin selector gets power ONLY when the tank has water (not RED)
;  and the machine is not STOPPED. Without power the selector
;  rejects the coin, so the customer gets the money back.
; =====================================================================
update_coin_power:
        lds  r18, stopped
        tst  r18
        brne cp_off
        lds  r18, low_alerted     ; tank still RED (until 15 %)
        tst  r18
        brne cp_off
        lds  r18, main_pct
        cpi  r18, LEVEL_RED
        brlo cp_off
        lds  r18, coin_power      ; --- should be ON ---
        tst  r18
        brne cp_ret
        sbi  IO(PORTC), 2         ; selector power ON
        ldi  r18, 1
        sts  coin_power, r18
        rcall now16
        sts  coin_on_time, r24
        sts  coin_on_time+1, r25
        ldi  r24, MSG_COIN_ON     ; "Coin slot ON / Insert coin"
        clr  r22
        call lcd_msg
cp_ret:
        ret
cp_off:
        cbi  IO(PORTC), 2         ; selector power OFF: coins fall back out
        lds  r18, coin_power      ; was it ON before?
        sts  coin_power, r1
        tst  r18
        breq cp_ret
        lds  r18, stopped         ; STOP shows its own message
        tst  r18
        brne cp_ret
        ldi  r24, MSG_COIN_OFF    ; "Coin slot OFF / No water"
        clr  r22
        call lcd_msg
        ret

; =====================================================================
;  handle_alarm: called every 300 ms
;  While the tank is RED (below 10 %):
;     beep for 20 s, quiet for 20 s, beep for 20 s, ... (repeats)
;  Stops as soon as the tank is not RED any more.
; =====================================================================
handle_alarm:
        lds  r18, main_pct
        cpi  r18, LEVEL_RED
        brlo la_low
        lds  r19, low_alerted     ; alarm running: keep it up to 15 %
        tst  r19
        breq la_notlow
        cpi  r18, LEVEL_RED+MARGIN
        brsh la_notlow
la_low:
        lds  r19, low_alerted     ; --- tank is RED ---
        tst  r19
        brne la_running
        ldi  r19, 1               ; just turned RED: start beeping
        sts  low_alerted, r19
        sts  alarm_on, r19
        rcall now16
        sts  alarm_start, r24
        sts  alarm_start+1, r25
la_running:
        rcall now16               ; r25:r24 = time in this part
        lds  r18, alarm_start
        lds  r19, alarm_start+1
        sub  r24, r18
        sbc  r25, r19
        lds  r19, alarm_on
        tst  r19
        breq la_quiet
        ldi  r18, hi8(ALARM_ON)   ; beeping part
        cpi  r24, lo8(ALARM_ON)
        cpc  r25, r18
        brsh la_switch
        sbi  IO(PIND), 4          ; toggle buzzer = beep, beep, beep...
        ret
la_quiet:
        cbi  IO(PORTD), 4         ; quiet part
        ldi  r18, hi8(ALARM_OFF)
        cpi  r24, lo8(ALARM_OFF)
        cpc  r25, r18
        brlo la_ret
la_switch:
        lds  r19, alarm_on        ; flip: beeping <-> quiet
        ldi  r18, 1
        eor  r19, r18
        sts  alarm_on, r19
        cbi  IO(PORTD), 4
        rcall now16
        sts  alarm_start, r24
        sts  alarm_start+1, r25
        ret
la_notlow:
        lds  r19, low_alerted     ; tank OK: stop the alarm
        tst  r19
        breq la_ret
        sts  low_alerted, r1
        sts  alarm_on, r1
        cbi  IO(PORTD), 4         ; buzzer OFF
la_ret:
        ret

; =====================================================================
;  vend_setup: called once from setup()
; =====================================================================
        .global vend_setup
vend_setup:
        sbi  IO(PORTB), 4         ; pump OFF before making it an output
        sbi  IO(DDRB), 4          ; D12 relay
        sbi  IO(DDRB), 0          ; D8  TRIG1
        sbi  IO(DDRB), 2          ; D10 TRIG2
        cbi  IO(DDRB), 1          ; D9  ECHO1
        cbi  IO(DDRB), 3          ; D11 ECHO2

        in   r24, IO(DDRD)        ; D4-D7 outputs (buzzer, LEDs)
        ori  r24, 0xF0
        andi r24, 0xF3            ; D2, D3 inputs (buttons)
        out  IO(DDRD), r24
        sbi  IO(PORTD), 2         ; pull-ups on buttons
        sbi  IO(PORTD), 3

        cbi  IO(PORTC), 3         ; valve CLOSED
        sbi  IO(DDRC), 3          ; A3 valve
        cbi  IO(PORTC), 2         ; coin selector power OFF at start
        sbi  IO(DDRC), 2          ; A2 coin selector power
        cbi  IO(DDRC), 1          ; A1 coin input
        sbi  IO(PORTC), 1         ; pull-up on coin input

        sts  coin_pulses, r1      ; clear variables
        sts  seen_pulses, r1
        sts  pumping, r1
        sts  refill_blocked, r1
        sts  supply_alerted, r1
        sts  stopped, r1
        sts  refill_wait, r1
        sts  low_alerted, r1
        sts  alarm_on, r1
        sts  coin_power, r1
        sts  last_read, r1
        sts  last_read+1, r1
        sts  main_mm, r1
        sts  main_mm+1, r1
        sts  supply_mm, r1
        sts  supply_mm+1, r1
        ldi  r24, 50
        sts  main_pct, r24
        sts  supply_pct, r24
        ldi  r24, 0x0C            ; both buttons released
        sts  last_btn, r24

        lds  r24, MEM(PCICR)      ; enable pin change interrupt on A1
        ori  r24, (1 << PCIE1)
        sts  MEM(PCICR), r24
        lds  r24, MEM(PCMSK1)
        ori  r24, (1 << PCINT9)
        sts  MEM(PCMSK1), r24

        rcall read_levels
        rcall update_leds
        rcall update_coin_power
        ret

; =====================================================================
;  vend_loop: called again and again from loop()
; =====================================================================
        .global vend_loop
vend_loop:
        push r16
        push r17

        rcall now16               ; read sensors every 300 ms
        lds  r18, last_read
        lds  r19, last_read+1
        movw r20, r24
        sub  r20, r18
        sbc  r21, r19
        ldi  r18, hi8(READ_EVERY)
        cpi  r20, lo8(READ_EVERY)
        cpc  r21, r18
        brlo vl_skip
        sts  last_read, r24
        sts  last_read+1, r25
        rcall read_levels
        lds  r18, stopped
        tst  r18
        breq vl_normal
        sbi  IO(PIND), 5          ; STOPPED: blink red LED (toggle)
        rjmp vl_skip
vl_normal:
        rcall update_leds
        rcall handle_alarm
        rcall update_coin_power
        lds  r24, main_pct        ; lcd_levels(mainPct, supplyPct, flags)
        lds  r22, supply_pct
        lds  r20, pumping         ; flag bit 0 = refilling
        cpi  r24, LEVEL_RED
        brsh vl_lcd
        ori  r20, 2               ; flag bit 1 = no more water
vl_lcd:
        call lcd_levels
vl_skip:
        rcall handle_buttons
        lds  r18, stopped
        tst  r18
        breq vl_run
        cli                       ; STOPPED: ignore coins and refill
        sts  coin_pulses, r1
        sei
        sts  seen_pulses, r1
        rjmp vl_end
vl_run:
        rcall handle_coin
        rcall handle_refill
vl_end:

        pop  r17
        pop  r16
        ret
