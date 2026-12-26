// Offline replay of the adapter. The engine executes queued commands later.
#include <cassert>
#include <cstdio>
#include <string>
#include <vector>

enum Btn { A, B, X, Y, LB, RB, LT, RT, L3, R3, DUP, DDOWN, DLEFT, DRIGHT, BACK, START };
const char* kPadKeyName[] = {"BUTTON_A","BUTTON_B","BUTTON_X","BUTTON_Y","BUTTON_LSHLDR","BUTTON_RSHLDR",
  "BUTTON_LTRIG","BUTTON_RTRIG","BUTTON_LSTICK","BUTTON_RSTICK","DPAD_UP","DPAD_DOWN","DPAD_LEFT","DPAD_RIGHT","BUTTON_BACK"};
const char* kDefaultBinds[] = {"+gostand","+stance","+usereload","weapnext","+smoke","+frag","+speed_throw","+attack",
  "+breath_sprint","+melee","+actionslot 1","+actionslot 2","+actionslot 3","+actionslot 4","+scores"};
int pad_key(int b) { return b + 1; }
const char* profile[START + 1]{};
const char* secondary[START + 1]{};
const char* binding_of(int key) { return profile[key - 1]; }
const char* waw_secondary_of(int key) { return secondary[key - 1]; }
bool waw_has_secondary(int key) { const char* s = secondary[key - 1]; return s && *s; }
std::vector<std::string> queue;
void cbuf(const char* line) { queue.emplace_back(line); }
void logmsg(const char*, ...) {}
#include "../kit/patches/iw-pad-waw-buttons.hpp"

int main() {
  using namespace waw_buttons;
  Bindings binds;
  Buttons buttons;
  binds.check(0, false);
  assert(queue.empty());
  profile[A] = "+custom";
  profile[RT] = "";
  secondary[B] = "+custom_sec";
  binds.check(1, true);
  assert(!binds.verified && queue.size() == START - 1 + 2);
  for (const auto& line : queue) {
    assert(line.find("bind BUTTON_A ") == std::string::npos);
    assert(line.find("bind2 BUTTON_B ") == std::string::npos);
  }
  queue.clear();
  binds.check(2, true);
  assert(queue.empty());
  assert(!buttons.dispatch(A, pad_key(A), true, 5));
  assert(!buttons.dispatch(START, 27, true, 5));
  assert(!buttons.dispatch(B, 27, true, 5));
  for (int b : {RT, X, LT, Y}) {
    assert(prompt(b) == kDefaultBinds[b]);
    assert(buttons.dispatch(b, pad_key(b), true, 10));
    profile[b] = kDefaultBinds[b];
    assert(buttons.dispatch(b, pad_key(b), false, 20));
    assert(!buttons.dispatch(b, pad_key(b), true, 30));
    assert(!buttons.dispatch(b, pad_key(b), false, 40));
  }
  assert((queue == std::vector<std::string>{"+attack 8 10\n","-attack 8 20\n","+usereload 3 10\n",
    "-usereload 3 20\n","+speed_throw 7 10\n","-speed_throw 7 20\n","weapnext\n"}));
  queue.clear();
  for (int i = 1; i < START; ++i) profile[i] = kDefaultBinds[i];
  // Primaries are all bound, but RT/LT secondary vehicle binds are still missing:
  // Bindings::check must still repair missing bind2 entries without overwriting primaries.
  binds.check(251, true);
  assert(!binds.verified && queue.size() == 2);
  assert(queue[0] == "bind2 BUTTON_LTRIG \"+reverse\"\n");
  assert(queue[1] == "bind2 BUTTON_RTRIG \"+gas\"\n");
  queue.clear();
  secondary[LT] = "+reverse";
  secondary[RT] = "+gas";
  binds.check(752, true);
  assert(queue.empty() && binds.verified && prompt(A) == profile[A]);
  profile[X] = nullptr;
  binds.check(1253, true);
  assert(!binds.verified && queue.size() == 1 && queue[0] == "bind BUTTON_X \"+usereload\"\n");
  queue.clear();
  binds.check(1254, false);
  binds.check(1255, true);
  assert(queue.size() == 1);
  // Secondary vehicle bind wiped while primary stays intact -> still repaired!
  profile[X] = kDefaultBinds[X];
  secondary[B] = nullptr;
  queue.clear();
  binds.check(1510, true);
  assert(!binds.verified && queue.size() == 1 && queue[0] == "bind2 BUTTON_B \"+handbrake\"\n");

  // Layout switching (Default -> Tactical -> Flipped -> Bumper Jumper -> Default):
  // updates managed stock-layout binds & vehicle bind2 while preserving custom bind on A and custom secondary on LT!
  secondary[B] = "+handbrake";
  secondary[LT] = "+custom_lt_vehicle";
  binds.check(2020, true, iwpad_layouts::ButtonLayout::Default);
  assert(binds.verified);
  queue.clear();
  binds.check(2030, true, iwpad_layouts::ButtonLayout::Tactical);
  // B -> +melee + clears managed +handbrake, R3 -> +stance/+handbrake, custom LT secondary preserved!
  bool sawBMelee = false, sawBClearSec = false, sawR3Stance = false, sawR3Handbrake = false, sawAClobber = false, sawLtClobber = false;
  for (const auto& line : queue) {
    if (line == "bind BUTTON_B \"+melee\"\n") sawBMelee = true;
    if (line == "bind2 BUTTON_B \"\"\n") sawBClearSec = true;
    if (line == "bind BUTTON_RSTICK \"+stance\"\n") sawR3Stance = true;
    if (line == "bind2 BUTTON_RSTICK \"+handbrake\"\n") sawR3Handbrake = true;
    if (line.find("bind BUTTON_A ") != std::string::npos) sawAClobber = true;
    if (line.find("bind2 BUTTON_LTRIG ") != std::string::npos) sawLtClobber = true;
  }
  assert(sawBMelee && sawBClearSec && sawR3Stance && sawR3Handbrake && !sawAClobber && !sawLtClobber);
  // If engine drops the bind2 clear command during load, Bindings::check stays unverified and retries!
  assert(!binds.verified);
  profile[B] = "+melee";
  profile[R3] = "+stance";
  secondary[R3] = "+handbrake";
  queue.clear();
  binds.check(2500, true, iwpad_layouts::ButtonLayout::Tactical);
  assert(!binds.verified && queue.size() == 1 && queue[0] == "bind2 BUTTON_B \"\"\n");
  secondary[B] = nullptr;
  queue.clear();
  binds.check(3000, true, iwpad_layouts::ButtonLayout::Tactical);
  assert(binds.verified && queue.empty());
  assert(std::string(prompt(B, iwpad_layouts::ButtonLayout::Tactical)) == "+melee");

  // Bumper Jumper Tactical: LB=+gostand, R3=+stance/+handbrake (already bound), B=+melee (custom bind on A still preserved!)
  queue.clear();
  binds.check(2040, true, iwpad_layouts::ButtonLayout::BumperJumper);
  bool sawLbJump = false, sawBjtAClobber = false;
  for (const auto& line : queue) {
    if (line == "bind BUTTON_LSHLDR \"+gostand\"\n") sawLbJump = true;
    if (line.find("bind BUTTON_A ") != std::string::npos) sawBjtAClobber = true;
  }
  assert(sawLbJump && !sawBjtAClobber);

  // Unbound direct dispatch under Flipped routes RB -> +attack and LB -> +speed_throw!
  profile[RB] = nullptr;
  profile[LB] = nullptr;
  queue.clear();
  assert(buttons.dispatch(RB, pad_key(RB), true, 100, iwpad_layouts::ButtonLayout::Flipped));
  assert(buttons.dispatch(RB, pad_key(RB), false, 120, iwpad_layouts::ButtonLayout::Flipped));
  assert(buttons.dispatch(LB, pad_key(LB), true, 130, iwpad_layouts::ButtonLayout::Flipped));
  assert(buttons.dispatch(LB, pad_key(LB), false, 150, iwpad_layouts::ButtonLayout::Flipped));
  assert((queue == std::vector<std::string>{
      "+attack 6 100\n", "-attack 6 120\n", "+speed_throw 5 130\n", "-speed_throw 5 150\n"}));
  puts("WaW button repair, layouts, vehicle bind2 repair, prompts, held controls, custom binds and reconnect passed");
}
