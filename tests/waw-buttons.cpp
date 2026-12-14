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
const char* binding_of(int key) { return profile[key - 1]; }
bool waw_has_secondary(int key) { return key == pad_key(B); }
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
  binds.check(251, true);
  assert(queue.empty() && binds.verified && prompt(A) == profile[A]);
  profile[X] = nullptr;
  binds.check(752, true);
  assert(!binds.verified && queue.size() == 1 && queue[0] == "bind BUTTON_X \"+usereload\"\n");
  queue.clear();
  binds.check(753, false);
  binds.check(754, true);
  assert(queue.size() == 1);
  puts("WaW button repair, prompts, held controls, custom binds and reconnect passed");
}
