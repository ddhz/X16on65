----------------------------------------------------------------------------------
-- Commander X16 for MEGA65
--
-- What the menu says about the board: R6 and R6A, nothing
--
-- One file per board: CORE-R6.xpr takes this one, CORE-R5.xpr board_r5.vhd. config.vhd uses the strings, scripts/config_vhd.py reads them.
--
-- done by DavidH in 2026 and licensed under GPL v3
----------------------------------------------------------------------------------

package board_pkg is

   constant BOARD_NOTE : string := "";       -- behind name and version, in the menu's headline
   constant BOARD_LINE : string := "\n";     -- the line below the title of each help page

end package board_pkg;
