; %include "maze.inc" declares each function, so that a program can call it.
; maze.c holds the functions, and says which register holds each argument and result.

extern move
extern turn_left
extern turn_right
extern can_move
extern can_turn_left
extern can_turn_right
