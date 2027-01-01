----------------------------------------------------------------------------------
-- Commander X16 for MEGA65
--
-- What the menu says about the board: R5, untested. Same package as in board_r6.vhd, only for CORE-R5.xpr
--
-- Nobody has run this core on an R5 yet. The word UNTESTED must stay until somebody has: scripts/make-release.py refuses the core without it.
--
-- done by DavidH in 2026 and licensed under GPL v3
----------------------------------------------------------------------------------

package board_pkg is

   constant BOARD_NOTE : string := " R5 UNTESTED";
   constant BOARD_LINE : string := " Board R5: UNTESTED, at your own risk\n";

end package board_pkg;
