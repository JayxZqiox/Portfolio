// Water Vending Machine Refill Automation System (Arduino Uno)
//
// All the machine logic is in ASSEMBLY, in the tab "vending.S":
// coin pulses (interrupt), valve, pump, both ultrasonic sensors,
// LEDs, buzzer, buttons (Button 1 = emergency stop), auto refill
// and the 30 s timeout.
//
// This file only starts the LCD and Serial Monitor and shows
// what the assembly code tells it to show.

#include <Wire.h>
#include <LiquidCrystal_I2C.h>

LiquidCrystal_I2C lcd(0x27, 16, 2);   // change to 0x3F if the LCD stays blank

// Functions written in assembly (vending.S)
extern "C" {
  void vend_setup(void);
  void vend_loop(void);

  // Called FROM the assembly code
  void lcd_levels(uint8_t mainPct, uint8_t supplyPct, uint8_t pumping);
  void lcd_msg(uint8_t code, uint8_t value);
  void lcd_end_msg(void);
  void debug_levels(uint16_t mainMm, uint16_t supplyMm, uint8_t mainPct, uint8_t supplyPct);
}

unsigned long msgUntil = 0;

// Shows a message from the assembly code (codes match MSG_... in vending.S)
void lcd_msg(uint8_t code, uint8_t value) {
  const char* line1 = "";
  const char* line2 = "";
  unsigned long hold = 2000;
  char buf[17];

  switch (code) {
    case 1:  line1 = "1 peso";         line2 = "Dispensing...";  hold = 2500; break;
    case 2:  line1 = "5 pesos";        line2 = "Dispensing...";  hold = 3500; break;
    case 3:  line1 = "No more water!"; line2 = "Don't put coin"; hold = 4000; break;
    case 5:  line1 = "Tank is full";   line2 = "No refill";      break;
    case 6:  snprintf(buf, sizeof(buf), "Supply: %d%%", value);
             line1 = buf;              line2 = "Supply OK";      break;
    case 7:  snprintf(buf, sizeof(buf), "Supply: %d%%", value);
             line1 = buf;              line2 = "Refill supply!"; hold = 3000; break;
    case 8:  line1 = "Refilling...";                             hold = 1500; break;
    case 9:  line1 = "Refill done";    line2 = "Tank full";      break;
    case 10: line1 = "Refill timeout"; line2 = "Check supply";   hold = 3000; break;
    case 11: line1 = "Supply empty!";  line2 = "Refill supply";  hold = 3000; break;
    case 12: line1 = "** STOPPED **";  line2 = "B1 = resume";    hold = 600000; break;
    case 13: line1 = "Resumed";        line2 = "System running"; hold = 1500; break;
    case 14: snprintf(buf, sizeof(buf), "Supply: %d%%", value);
             line1 = buf;              line2 = "Manual refill..."; hold = 2000; break;
    case 15: line1 = "Tank low!";
             snprintf(buf, sizeof(buf), "Refill in %d s", value);
             line2 = buf;                                        hold = 1200; break;
    case 16: line1 = "Coin slot OFF";  line2 = "No water";       hold = 2500; break;
    case 17: line1 = "Coin slot ON";   line2 = "Insert coin";    hold = 2000; break;
  }

  lcd.clear();
  lcd.setCursor(0, 0);
  lcd.print(line1);
  lcd.setCursor(0, 1);
  lcd.print(line2);
  msgUntil = millis() + hold;
}

void lcd_end_msg(void) {
  msgUntil = 0;
}

// Normal screen: water levels (R = refilling)
// flags bit 0 = refilling, bit 1 = tank too low (decided in vending.S)
void lcd_levels(uint8_t mainPct, uint8_t supplyPct, uint8_t pumping) {
  if (millis() < msgUntil) return;   // a message is still showing
  if (pumping & 2) {                 // tank RED: no more water
    lcd.setCursor(0, 0);
    lcd.print("No more water!  ");
    lcd.setCursor(0, 1);
    lcd.print((pumping & 1) ? "Refilling...    " : "Coin slot OFF   ");
    return;
  }
  char buf[17];
  snprintf(buf, sizeof(buf), "Tank:   %3d%% %s", mainPct, (pumping & 1) ? "R" : " ");
  lcd.setCursor(0, 0);
  lcd.print(buf);
  snprintf(buf, sizeof(buf), "Supply: %3d%%    ", supplyPct);
  lcd.setCursor(0, 1);
  lcd.print(buf);
}

// Serial Monitor (9600): use these numbers to set the distances in vending.S
void debug_levels(uint16_t mainMm, uint16_t supplyMm, uint8_t mainPct, uint8_t supplyPct) {
  Serial.print("Main: ");
  Serial.print(mainMm);
  Serial.print(" mm (");
  Serial.print(mainPct);
  Serial.print("%)   Supply: ");
  Serial.print(supplyMm);
  Serial.print(" mm (");
  Serial.print(supplyPct);
  Serial.println("%)");
}

void setup() {
  Serial.begin(9600);
  lcd.init();
  lcd.backlight();
  lcd.setCursor(0, 0);
  lcd.print("Water Vending");
  lcd.setCursor(0, 1);
  lcd.print("System Ready");
  delay(1500);
  lcd.clear();

  vend_setup();   // assembly
}

void loop() {
  vend_loop();    // assembly
}
