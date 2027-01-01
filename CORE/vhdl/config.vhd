----------------------------------------------------------------------------------
-- MiSTer2MEGA65 Framework
--
-- Configuration data for the Shell
--
-- MiSTer2MEGA65 done by sy2002 and MJoergen in 2023 and licensed under GPL v3; changed for the X16 by DavidH in 2026
----------------------------------------------------------------------------------

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

library work;
use work.board_pkg.all;     -- BOARD_NOTE, BOARD_LINE: board_r6.vhd or board_r5.vhd, chosen by the project file

entity config is
port (
   clk_i       : in std_logic;

   -- bits 27 .. 12:    select configuration data block; called "Selector" hereafter
   -- bits 11 downto 0: address the up to 4k the configuration data
   address_i   : in std_logic_vector(27 downto 0);

   -- config data
   data_o      : out std_logic_vector(15 downto 0)
);
end entity config;

architecture beh of config is

--------------------------------------------------------------------------------------------------------------------
-- String and character constants (specific for the Anikki-16x16 font)
--------------------------------------------------------------------------------------------------------------------

-- !!! DO NOT TOUCH !!!
constant CHR_LINE_1  : character := character'val(196);
constant CHR_LINE_5  : string := CHR_LINE_1 & CHR_LINE_1 & CHR_LINE_1 & CHR_LINE_1 & CHR_LINE_1;
constant CHR_LINE_10 : string := CHR_LINE_5 & CHR_LINE_5;
constant CHR_LINE_50 : string := CHR_LINE_10 & CHR_LINE_10 & CHR_LINE_10 & CHR_LINE_10 & CHR_LINE_10;

--------------------------------------------------------------------------------------------------------------------
-- Name and version of the core, and the name of the menu's settings file: written here only
--------------------------------------------------------------------------------------------------------------------

constant X16_VERSION  : string := "1.0";
constant X16_NAME     : string := "X16/65 " & X16_VERSION & BOARD_NOTE;

-- One byte per menu line, so an old file selects wrong items in a new menu: count the name up with every change of
-- OPTM_ITEMS or OPTM_GROUPS, even if the number of lines stays the same. scripts/make-config.sh writes the file.
constant X16_CFG_NAME : string := "x16cfg11";

--------------------------------------------------------------------------------------------------------------------
-- Welcome and Help Screens (Selectors 0x1000 .. 0x1FFF)
--------------------------------------------------------------------------------------------------------------------

-- define the amount of WHS array elements: between 1 and 16
constant WHS_RECORDS   : natural := 2;

-- define the maximum amount of pages per WHS array element: between 1 and 256
-- (this is necessary because Vivado does not support unconstrained arrays in a record)
constant WHS_MAX_PAGES : natural := 4;

 -- !!! DO NOT TOUCH !!!
constant SEL_WHS           : std_logic_vector(15 downto 0) := x"1000";
type WHS_INDEX_TYPE is array (0 to WHS_MAX_PAGES - 1) of natural;
type WHS_RECORD_TYPE is record
   page_count  : natural;
   page_start  : WHS_INDEX_TYPE;
   page_length : WHS_INDEX_TYPE;
end record;
type WHS_RECORD_ARRAY_TYPE is array (0 to WHS_RECORDS - 1) of WHS_RECORD_TYPE;

-- START YOUR CONFIGURATION BELOW THIS LINE

-- Define all your screens as string constants. They will be synthesized as ROMs.
-- You can name these string constants as you want to, as long as you make them part of the WHS array (see below).
--
-- WHS array position 0 is defined as the "Welcome Screen" as controled by WELCOME_ACTIVE and WELCOME_AT_RESET.
-- If you are not using a Welcome Screen but only Help menu items, then you need to leave WHS array pos. 0 empty.
--
-- WHS array position 1 and onwards is for all the Option Menu items tagged as "Help": The first one in the
-- Options menu is WHS array pos. 1, the second one in the menu is WHS array pos. 2 and so on.
--
-- Maximum 16 WHS array positions: The selector's bits 11 downto 8 select the WHS array position; 0=Welcome Screen
-- That means a maximum of 15 menu items in the Options menu can be tagged as "Help"
-- The selector's bits 7 downto 0 are selecting the page within the WHS array, so maximum 256 pages per Welcome Screen or Help menu item
--
-- Within a selector's address range, address 0 is the beginning of the string itself, while address 0xFFF of the 4k
-- window contains the amount of pages, so each zero-terminated string can be up to 4095 bytes = 4094 characters long.

-- The screen is 40 x 30 characters with a frame: at most 38 characters in a line and 28 lines, ASCII only, no backslash but
-- "\n", and < and > appear as arrows. scripts/check-menu.py checks this and the table below.

-- Not shown: WELCOME_ACTIVE below is false
constant SCR_WELCOME : string :=

   "\n " & X16_NAME & "\n" &
   " Commander X16 for the MEGA65\n\n" &

   " MiSTer core by Jean-Yves Vinet\n" &
   " Powered by MiSTer2MEGA65,\n" &
   " done by sy2002 and MJoergen\n\n" &

   " Press Space to continue.\n";

-- Pages of the menu line "Help"
constant SCR_HELP_KEYS : string :=
   "\n X16/65: keyboard              1 of 4\n" &
   BOARD_LINE &
   " Keys type what is printed on them.\n" &
   " For the X16's other keys:\n" &
   "\n" &
   " MEGA                 Commodore, Alt\n" &
   " ALT                  right Alt\n" &
   " NO SCROLL            40/80 DISPLAY\n" &
   " MEGA + cursor up     Page Up\n" &
   " MEGA + cursor down   Page Down\n" &
   " MEGA + INST/DEL      Delete\n" &
   " F13                  End of line\n" &
   " Shift + F13          Screen bottom\n" &
   "\n" &
   " 'ALT: extra X16 keys' in the menu:\n" &
   " ALT + another key gives the keypad,\n" &
   " Insert and others, see the README.\n" &
   " RUN/STOP + RESTORE   back to BASIC\n" &
   " CTRL + MEGA + INST/DEL     X16 reset\n" &
   "\n" &
   " CTRL + O: ISO mode, with { } | ~ _\n" &
   " Accents: MEGA + arrow left,E,6,U,N,C\n" &
   " After KEYMAP with another layout\n" &
   " some symbols are wrong.\n" &
   "\n Cursor left, right: page\n" &
   " Space: back to the menu\n";

constant SCR_HELP_JOY : string :=
   "\n X16/65: joysticks and mouse   2 of 4\n" &
   BOARD_LINE &
   " Port 1 is JOY(1), port 2 is JOY(2).\n" &
   "\n" &
   " Fire                 B\n" &
   " 2nd, 3rd button      A, X\n" &
   " ALT + RESTORE        Start, JOY(1)\n" &
   "\n" &
   " 'Pad buttons on keys' adds for JOY(1)\n" &
   "\n" &
   " Z or MEGA   B      X or CTRL  A\n" &
   " A           Y      S          X\n" &
   " D           L      C          R\n" &
   " left Shift  Select RETURN     Start\n" &
   "\n" &
   " 'Swap joystick ports' does not move\n" &
   " the keys: they stay with JOY(1).\n" &
   "\n" &
   " Mouse: a Commodore 1351 in either\n" &
   " port is found by itself.\n" &
   "\n" &
   " Not tested with real ones yet: mouse,\n" &
   " 2nd and 3rd button.\n" &
   "\n Cursor left, right: page\n" &
   " Space: back to the menu\n";

constant SCR_HELP_FILES : string :=
   "\n X16/65: cartridges and files  3 of 4\n" &
   BOARD_LINE &
   " The SD card in the tray slot is for\n" &
   " this menu, the one in the rear slot\n" &
   " is the X16's own disk.\n" &
   "\n" &
   " Cartridges: .crt, .bin, .rom files on\n" &
   " the tray card. The X16 restarts with\n" &
   " the one chosen. <None> takes it out.\n" &
   " After power-off, load it again.\n" &
   " Its NVRAM is not saved.\n" &
   "\n" &
   " In the folder /X16 of the tray card:\n" &
   "\n" &
   " rom.bin    the X16's ROM, your copy\n" &
   " " & X16_CFG_NAME & "   settings of this menu\n" &
   " x16nvram   settings of the X16 (MENU)\n" &
   "\n" &
   " The core cannot create the last two:\n" &
   " copy them once from the download.\n" &
   " Leave the card in for saving.\n" &
   "\n" &
   " CPU and RAM change at the next reset\n" &
   " of the X16.\n" &
   "\n Cursor left, right: page\n" &
   " Space: back to the menu\n";

constant SCR_HELP_ABOUT : string :=
   "\n X16/65 " & X16_VERSION & ": credits           4 of 4\n" &
   BOARD_LINE &
   " This core is a port of the Commander\n" &
   " X16 core for MiSTer to the MEGA65.\n" &
   " It is not an official X16 product.\n" &
   "\n" &
   " MiSTer X16 core  Jean-Yves Vinet\n" &
   " Port to MEGA65   David Hernandez\n" &
   " MiSTer2MEGA65    sy2002, MJoergen\n" &
   " 65C816           Sergiy Dvodnenko\n" &
   " 65C02            MJoergen\n" &
   " VERA             Frank van den Hoef\n" &
   " VERA FX          JeffreyH\n" &
   " YM2151           Sehyeon Kim\n" &
   " Video, sound     MiSTer community\n" &
   "\n" &
   " Free software, GNU GPL version 3,\n" &
   " without any warranty. Some parts have\n" &
   " other licences. All authors, licences\n" &
   " and the source: see the download.\n" &
   "\n" &
   " The X16's ROM is not included.\n" &
   "\n Cursor left, right: page\n" &
   " Space: back to the menu\n";

-- Concatenate all your Welcome and Help screens into one large string, so that during synthesis one large string ROM can be build.
constant WHS_DATA : string := SCR_WELCOME & SCR_HELP_KEYS & SCR_HELP_JOY & SCR_HELP_FILES & SCR_HELP_ABOUT;

-- The WHS array needs the start address of each page. As a best practice: Just define some constants, that you can name for example
-- just like you named the string constants and then add _START. Use the 'length attribute of VHDL to add up all previous strings
-- so that the Synthesis tool can calculate the start addresses: Your first string starts at zero, your next one at the address which
-- is equal to the length of the first one, your next one at the address which is equal to the sum of the previous ones, and so on.
constant SCR_WELCOME_START    : natural := 0;
constant SCR_HELP_KEYS_START  : natural := SCR_WELCOME_START + SCR_WELCOME'length;
constant SCR_HELP_JOY_START   : natural := SCR_HELP_KEYS_START + SCR_HELP_KEYS'length;
constant SCR_HELP_FILES_START : natural := SCR_HELP_JOY_START + SCR_HELP_JOY'length;
constant SCR_HELP_ABOUT_START : natural := SCR_HELP_FILES_START + SCR_HELP_FILES'length;

-- Fill the WHS array with page start addresses and the length of each page.
-- Make sure that array element 0 is always your Welcome page. If you don't use a welcome page, fill everything with zeros.
constant WHS : WHS_RECORD_ARRAY_TYPE := (
   --- Welcome Screen
   0 => (page_count    => 1,
         page_start    => (0 => SCR_WELCOME_START, others => 0),
         page_length   => (0 => SCR_WELCOME'length, others => 0)),
   -- Help pages of the menu line "Help"
   1 => (page_count    => 4,
         page_start    => (0 => SCR_HELP_KEYS_START, 1 => SCR_HELP_JOY_START, 2 => SCR_HELP_FILES_START, 3 => SCR_HELP_ABOUT_START),
         page_length   => (0 => SCR_HELP_KEYS'length, 1 => SCR_HELP_JOY'length, 2 => SCR_HELP_FILES'length, 3 => SCR_HELP_ABOUT'length))
);

--------------------------------------------------------------------------------------------------------------------
-- Set start folder for file browser and specify config file for menu persistence (Selectors 0x0100 and 0x0101)
--------------------------------------------------------------------------------------------------------------------

-- !!! DO NOT TOUCH !!!
constant SEL_DIR_START     : std_logic_vector(15 downto 0) := x"0100";
constant SEL_CFG_FILE      : std_logic_vector(15 downto 0) := x"0101";

-- START YOUR CONFIGURATION BELOW THIS LINE

constant DIR_START         : string := "/X16";
constant CFG_FILE          : string := "/X16/" & X16_CFG_NAME;     -- X16_CFG_NAME: at the top of this file

--------------------------------------------------------------------------------------------------------------------
-- General configuration settings: Reset, Pause, OSD behavior, Ascal, etc. (Selector 0x0110)
--------------------------------------------------------------------------------------------------------------------

constant SEL_GENERAL       : std_logic_vector(15 downto 0) := x"0110";  -- !!! DO NOT TOUCH !!!

-- START YOUR CONFIGURATION BELOW THIS LINE

-- at a minimum, keep the reset line active for this amount of "QNICE loops" (see gencfg.asm).
-- "0" means: deactivate this feature
constant RESET_COUNTER     : natural := 100;

-- put the core in PAUSE state if any OSD opens
-- The X16 does not pause: the core uses this signal as "the menu is open", to release the paddle lines (joypad.vhd)
constant OPTM_PAUSE        : boolean := true;

-- show the welcome screen in general
constant WELCOME_ACTIVE    : boolean := false;

-- shall the welcome screen also be shown after the core is reset?
-- (only relevant if WELCOME_ACTIVE is true)
constant WELCOME_AT_RESET  : boolean := false;

-- keyboard and joystick connection during reset and OSD
constant KEYBOARD_AT_RESET : boolean := false;
constant JOY_1_AT_RESET    : boolean := false;
constant JOY_2_AT_RESET    : boolean := false;

constant KEYBOARD_AT_OSD   : boolean := false;
constant JOY_1_AT_OSD      : boolean := false;
constant JOY_2_AT_OSD      : boolean := false;

-- Avalon Scaler settings (see ascal.vhd, used for HDMI output only)
-- 0=set ascal mode (via QNICE's ascal_mode_o) to the value of the config.vhd constant ASCAL_MODE
-- 1=do nothing, leave ascal mode alone, custom QNICE assembly code can still change it via M2M$ASCAL_MODE
--               and QNICE's CSR will be set to not automatically sync ascal_mode_i
-- 2=keep ascal mode in sync with the QNICE input register ascal_mode_i:
--   use this if you want to control the ascal mode for example via the Options menu
--   where you would wire the output of certain options menu bits with ascal_mode_i
constant ASCAL_USAGE       : natural := 2;
constant ASCAL_MODE        : natural := 0;   -- see ascal.vhd for the meaning of this value

-- Save on-screen-display settings if the file specified by CFG_FILE exists and if it has
-- the length of OPTM_SIZE bytes. If the first byte of the file has the value 0xFF then it
-- is considered as "default", i.e. the menu items specified by OPTM_G_STDSEL are selected.
-- If the file does not exists, then settings are not saved and OPTM_G_STDSEL always denotes the standard settings.
constant SAVE_SETTINGS     : boolean := true;

-- Delay in ms between the last write request to a virtual drive from the core and the start of the
-- cache flushing (i.e. writing to the SD card). Since every new write from the core invalidates the cache,
-- and therefore leads to a completely new writing of the cache (flushing), this constant prevents thrashing.
-- The default is 2 seconds (2000 ms). Should be reasonable for many systems, but if you have a very fast
-- or very slow system, you might need to change this constant.
--
-- Constraint (@TODO): Currently we have only one constant for all virtual drives, i.e. the delay is
-- the same for all virtual drives. This might be absolutely OK; future will tell. If we need to have
-- more flexibility: vdrives.vhd already supports one delay per virtual drive. All what would need
-- to be done in such a case is: Enhance config.vhd to have more constants plus enhance the initialization
-- routine VD_INIT in vdrives.asm (tagged by @TODO) to store different values in the appropriate registers.
constant VD_ANTI_THRASHING_DELAY : natural := 2000;

-- Amount of bytes saved in one iteration of the background saving (buffer flushing) process
-- Constraint (@TODO): Similar constraint as in VD_ANTI_THRASHING_DELAY: Only one value for all drives.
-- shell.asm and shell_vars.asm already supports distinct values per drive; config.vhd and VD_INIT would
-- needs to be updated in case we would need this feature in future
constant VD_ITERATION_SIZE       : natural := 100;

--------------------------------------------------------------------------------------------------------------------
-- Name and version of the core  (Selector 0x0200)
--------------------------------------------------------------------------------------------------------------------

-- !!! DO NOT TOUCH !!!
constant SEL_CORENAME      : std_logic_vector(15 downto 0) := x"0200";

-- START YOUR CONFIGURATION BELOW THIS LINE

-- Currently this is only used in the debug console. Use the welcome screen and the
-- help system to display the name and version of your core to the end user
constant CORENAME          : string := X16_NAME;

--------------------------------------------------------------------------------------------------------------------
-- "Help" menu / Options menu  (Selectors 0x0300 .. 0x0312): DO NOT TOUCH
--------------------------------------------------------------------------------------------------------------------

-- !!! DO NOT TOUCH !!! Selectors for accessing the menu configuration data
constant SEL_OPTM_ITEMS       : std_logic_vector(15 downto 0) := x"0300";
constant SEL_OPTM_GROUPS      : std_logic_vector(15 downto 0) := x"0301";
constant SEL_OPTM_STDSEL      : std_logic_vector(15 downto 0) := x"0302";
constant SEL_OPTM_LINES       : std_logic_vector(15 downto 0) := x"0303";
constant SEL_OPTM_START       : std_logic_vector(15 downto 0) := x"0304";
constant SEL_OPTM_ICOUNT      : std_logic_vector(15 downto 0) := x"0305";
constant SEL_OPTM_MOUNT_DRV   : std_logic_vector(15 downto 0) := x"0306";
constant SEL_OPTM_SINGLESEL   : std_logic_vector(15 downto 0) := x"0307";
constant SEL_OPTM_MOUNT_STR   : std_logic_vector(15 downto 0) := x"0308";
constant SEL_OPTM_DIMENSIONS  : std_logic_vector(15 downto 0) := x"0309";
constant SEL_OPTM_SAVING_STR  : std_logic_vector(15 downto 0) := x"030A";
constant SEL_OPTM_HELP        : std_logic_vector(15 downto 0) := x"0310";
constant SEL_OPTM_CRTROM      : std_logic_vector(15 downto 0) := x"0311";
constant SEL_OPTM_CRTROM_STR  : std_logic_vector(15 downto 0) := x"0312";

-- !!! DO NOT TOUCH !!! Configuration constants for OPTM_GROUPS (shell.asm and menu.asm expect them to be like this)
constant OPTM_G_TEXT       : integer := 16#00000#;         -- text that cannot be selected
constant OPTM_G_CLOSE      : integer := 16#000FF#;        -- menu items that closes menu
constant OPTM_G_STDSEL     : integer := 16#00100#;        -- item within a group that is selected by default
constant OPTM_G_LINE       : integer := 16#00200#;        -- draw a line at this position
constant OPTM_G_START      : integer := 16#00400#;        -- selector / cursor position after startup (only use once!)
                                                          -- 16#00800# is used in OPTM_G_MOUNT_DRV (OPTM_G_SINGLESEL)
constant OPTM_G_HEADLINE   : integer := 16#01000#;        -- like OPTM_G_TEXT but will be shown in a brigher color
                                                          -- 16#02000# is used in OPTM_G_HELP (plus OPTM_G_SINGLESEL)
                                                          -- 16#04000# is used in OPTM_G_SUBMENU
constant OPTM_G_SINGLESEL  : integer := 16#08000#;        -- single select item
constant OPTM_G_MOUNT_DRV  : integer := 16#08800#;        -- line item means: mount drive; first occurance = drive 0, second = drive 1, ...
constant OPTM_G_HELP       : integer := 16#0A000#;        -- line item means: help screen; first occurance = WHS(1), second = WHS(2), ...
constant OPTM_G_SUBMENU    : integer := 16#0C000#;        -- starts/ends a section that is treated as submenu
constant OPTM_G_LOAD_ROM   : integer := 16#18000#;        -- line item means: load ROM; first occurance = rom 0, second = rom 1, ...

constant OPTM_GTC          : natural := 17;                -- Amount of significant bits in OPTM_G_* constants

-- @TODO/REMINDER: If we added in future more configuration constants that are not meant to be saved in the
-- configuration file, such as OPTM_G_MOUNT_DRV and OPTM_G_LOAD_ROM, then we need to make sure that we
-- also extend _ROSMS_4A and _ROSMC_NEXTBIT in options.asm accordingly.
-- Also: Right now OPTM_G_SUBMENU cannot have a "selected" state (and therefore cannot be saved in the config file)
-- and therefore _ROSMS_4A and _ROSMC_NEXTBIT are not yet handling the situation. If we decided to change that in future,
-- we would need to define the right semantics everywhere.

--------------------------------------------------------------------------------------------------------------------
-- "Help" menu / Options menu: START YOUR CONFIGURATION BELOW THIS LINE
--------------------------------------------------------------------------------------------------------------------

-- Strings with which %s will be replaced in case the menu item is of type OPTM_G_MOUNT_DRV
constant OPTM_S_MOUNT      : string := "<Mount Drive>";     -- no disk image mounted, yet
constant OPTM_S_CRTROM     : string := "<None>";            -- no cartridge; the same text as the file browser's first entry (m2m-rom.asm)
constant OPTM_S_SAVING     : string := "<Saving>";          -- the internal write cache is dirty and not yet written back to the SD card

-- Size of menu and menu items
-- CAUTION: 1. End each line (also the last one) with a \n and make sure empty lines / separator lines are only consisting of a "\n"
--             Do use a lower case \n. If you forget one of them or if you use upper case, you will run into undefined behavior.
--          2. Start each line that contains an actual menu item (multi- or single-select) with a Space character,
--             otherwise you will experience visual glitches.
constant OPTM_SIZE         : natural := 41;  -- amount of items including empty lines:
                                             -- needs to be equal to the number of lines in OPTM_ITEMS and amount of items in OPTM_GROUPS
                                             -- IMPORTANT: If SAVE_SETTINGS is true and OPTM_SIZE changes: Make sure to re-generate and
                                             -- and re-distribute the config file, under a new name (CFG_FILE): scripts/make-config.sh

-- Net size of the Options menu on the screen in characters (excluding the frame, which is hardcoded to two characters)
-- Without submenus: Use OPTM_SIZE as height, otherwise count how large the actually visible main menu is.
-- That is wrong for a submenu taller than the main menu (seen on hardware): the firmware draws it
-- in the same window (menu.asm, OPTM_SHOW). Here the main menu is the tallest one, 16 lines; the submenus have 11, 8 and 6.
constant OPTM_DX           : natural := 23;
constant OPTM_DY           : natural := 16;

-- The number of a line is its bit in qnice_osm_control_i and main_osm_control_i: keep C_MENU_* in mega65.vhd in step.
-- scripts/check-menu.py checks this, the line numbers below and the sizes.
constant OPTM_ITEMS        : string :=

   " " & X16_NAME & "\n"   &    --  0
   "\n"                     &    --  1

   " HDMI: %s\n"            &    --  2 HDMI submenu
   " HDMI Settings\n"       &    --  3
   "\n"                     &    --  4
   " 720p 50 Hz 16:9\n"     &    --  5
   " 720p 60 Hz 16:9\n"     &    --  6
   " 576p 50 Hz 4:3\n"      &    --  7
   " 576p 50 Hz 5:4\n"      &    --  8
   " 640x480 60 Hz\n"       &    --  9
   " 720x480 59.94 Hz\n"    &    -- 10
   " 800x600 60 Hz\n"       &    -- 11
   "\n"                     &    -- 12
   " Back to main menu\n"   &    -- 13

   "\n"                     &    -- 14
   " HDMI: CRT emulation\n" &    -- 15
   " Sound filter\n"        &    -- 16

   " Headphones: %s\n"      &    -- 17 Headphones submenu, the firmware reads lines 20 to 23 (m2m-rom.asm)
   " 3.5 mm jack, not HDMI\n" &   -- 18
   "\n"                     &    -- 19
   " 0 dB\n"                &    -- 20
   " -10 dB\n"              &    -- 21
   " -20 dB\n"              &    -- 22
   " -30 dB\n"              &    -- 23
   "\n"                     &    -- 24
   " Back to main menu\n"   &    -- 25

   " ALT: extra X16 keys\n" &    -- 26 keypad and others
   " Pad buttons on keys\n" &    -- 27
   " Swap joystick ports\n" &    -- 28
   " 2 MB RAM\n"            &    -- 29

   " CPU: %s\n"             &    -- 30 CPU submenu
   " From next X16 reset\n" &    -- 31 the line above shows the choice, not the CPU that runs
   "\n"                     &    -- 32
   " 65C816\n"              &    -- 33
   " 65C02\n"               &    -- 34
   "\n"                     &    -- 35
   " Back to main menu\n"   &    -- 36

   " Cartridge:%s\n"        &    -- 37 load line: OPTM_S_CRTROM or the file's name
   "\n"                     &    -- 38
   " Help\n"                &    -- 39 pages: WHS(1)
   " Close Menu\n";              -- 40

-- define your own constants here and choose meaningful names
-- make sure that your first group uses the value 1 (0 means "no menu item", such as text and line),
-- and be aware that you can only have a maximum of 254 groups (255 means "Close Menu");
-- also make sure that your group numbers are monotonic increasing (e.g. 1, 2, 3, 4, ...)
-- single-select items and therefore also drive mount items need to have unique identifiers
constant OPTM_G_HDMI       : integer := 1;
constant OPTM_G_CRT        : integer := 2;
constant OPTM_G_FILTER     : integer := 3;
constant OPTM_G_HEADPHONES : integer := 4;     -- read by the firmware (m2m-rom.asm)
constant OPTM_G_ALT_LAYER  : integer := 5;
constant OPTM_G_JOY_KEYS   : integer := 6;
constant OPTM_G_JOY_SWAP   : integer := 7;
constant OPTM_G_RAM_2MB    : integer := 8;
constant OPTM_G_CPU        : integer := 9;
constant OPTM_G_CART_LOAD  : integer := 10;    -- read by the firmware (m2m-rom.asm)
constant OPTM_G_HELP_PAGES : integer := 11;

-- !!! DO NOT TOUCH !!!
type OPTM_GTYPE is array (0 to OPTM_SIZE - 1) of integer range 0 to 2**OPTM_GTC- 1;

-- define your menu groups: which menu items are belonging together to form a group?
-- where are separator lines? which items should be selected by default?
-- make sure that you have exactly the same amount of entries here than in OPTM_ITEMS and defined by OPTM_SIZE
constant OPTM_GROUPS       : OPTM_GTYPE := ( OPTM_G_TEXT + OPTM_G_HEADLINE,            -- Headline: name and version
                                             OPTM_G_LINE,                              -- Line

                                             OPTM_G_SUBMENU + OPTM_G_START,            -- HDMI submenu block: START: "HDMI: %s", cursor start position
                                             OPTM_G_TEXT + OPTM_G_HEADLINE,            -- Headline "HDMI Settings"
                                             OPTM_G_LINE,                              -- Line
                                             OPTM_G_HDMI,                              -- 720p 50 Hz 16:9
                                             OPTM_G_HDMI + OPTM_G_STDSEL,              -- 720p 60 Hz 16:9, selected by default
                                             OPTM_G_HDMI,                              -- 576p 50 Hz 4:3
                                             OPTM_G_HDMI,                              -- 576p 50 Hz 5:4
                                             OPTM_G_HDMI,                              -- 640x480 60 Hz
                                             OPTM_G_HDMI,                              -- 720x480 59.94 Hz
                                             OPTM_G_HDMI,                              -- 600p 60 Hz
                                             OPTM_G_LINE,                              -- Line
                                             OPTM_G_CLOSE + OPTM_G_SUBMENU,            -- Close submenu / back to main menu
                                                                                       -- HDMI submenu block: END

                                             OPTM_G_LINE,                              -- Line
                                             OPTM_G_CRT     + OPTM_G_SINGLESEL,        -- On/Off toggle ("Single Select")
                                             OPTM_G_FILTER   + OPTM_G_SINGLESEL + OPTM_G_STDSEL,   -- Sound filter, on by default

                                             OPTM_G_SUBMENU,                           -- Headphones submenu block: START: "Headphones: %s"
                                             OPTM_G_TEXT + OPTM_G_HEADLINE,            -- Headline "3.5 mm jack, not HDMI"
                                             OPTM_G_LINE,                              -- Line
                                             OPTM_G_HEADPHONES,                        -- 0 dB
                                             OPTM_G_HEADPHONES,                        -- -10 dB
                                             OPTM_G_HEADPHONES,                        -- -20 dB
                                             OPTM_G_HEADPHONES + OPTM_G_STDSEL,        -- -30 dB, selected by default
                                             OPTM_G_LINE,                              -- Line
                                             OPTM_G_CLOSE + OPTM_G_SUBMENU,            -- Close submenu / back to main menu
                                                                                       -- Headphones submenu block: END

                                             OPTM_G_ALT_LAYER + OPTM_G_SINGLESEL,      -- ALT with another key: the X16's extra keys
                                             OPTM_G_JOY_KEYS + OPTM_G_SINGLESEL,       -- Keys press joystick 1's buttons
                                             OPTM_G_JOY_SWAP + OPTM_G_SINGLESEL,       -- Swap joystick ports
                                             OPTM_G_RAM_2MB  + OPTM_G_SINGLESEL + OPTM_G_STDSEL,   -- 2 MB instead of 512 KB, from the next X16 reset on

                                             OPTM_G_SUBMENU,                           -- CPU submenu block: START: "CPU: %s"
                                             OPTM_G_TEXT + OPTM_G_HEADLINE,            -- Headline "From next X16 reset"
                                             OPTM_G_LINE,                              -- Line
                                             OPTM_G_CPU + OPTM_G_STDSEL,               -- 65C816, selected by default
                                             OPTM_G_CPU,                               -- 65C02
                                             OPTM_G_LINE,                              -- Line
                                             OPTM_G_CLOSE + OPTM_G_SUBMENU,            -- Close submenu / back to main menu
                                                                                       -- CPU submenu block: END

                                             OPTM_G_CART_LOAD + OPTM_G_LOAD_ROM,       -- Load a cartridge: C_CRTROMS_MAN in globals.vhd
                                             OPTM_G_LINE,                              -- Line
                                             OPTM_G_HELP_PAGES + OPTM_G_HELP,          -- Help
                                             OPTM_G_CLOSE                              -- Close Menu
                                           );

--------------------------------------------------------------------------------------------------------------------
-- !!! CAUTION: M2M FRAMEWORK CODE !!! DO NOT TOUCH ANYTHING BELOW THIS LINE !!!
--------------------------------------------------------------------------------------------------------------------

--------------------------------------------------------------------------------------------------------------------
-- Address Decoding
--------------------------------------------------------------------------------------------------------------------

begin

addr_decode : process(clk_i)
   -- return ASCII value of given string at the position defined by index (zero-based)
   pure function str2data(str : string; index : integer) return std_logic_vector is
   variable strpos : integer;
   begin
      strpos := index + 1;
      if strpos <= str'length then
         return std_logic_vector(to_unsigned(character'pos(str(strpos)), 16));
      else
         return X"0000"; -- zero terminated strings
      end if;
   end function str2data;

   -- return the dimensions of the Options menu
   pure function getDXDY(dx, dy, index: natural) return std_logic_vector is
   begin
      case index is
         when 0 => return std_logic_vector(to_unsigned(dx + 2, 16));
         when 1 => return std_logic_vector(to_unsigned(dy + 2, 16));
         when others => return X"0000";
      end case;
   end function getDXDY;

   -- convert bool to std_logic_vector
   pure function bool2slv(b: boolean) return std_logic_vector is
   begin
      if b then
         return x"0001";
      else
         return x"0000";
      end if;
   end function bool2slv;

   -- return the General Configuration settings
   function getGenConf(index: natural) return std_logic_vector is
   begin
      case index is
         when 1      => return std_logic_vector(to_unsigned(RESET_COUNTER, 16));
         when 2      => return bool2slv(OPTM_PAUSE);
         when 3      => return bool2slv(WELCOME_ACTIVE);
         when 4      => return bool2slv(WELCOME_AT_RESET);
         when 5      => return bool2slv(KEYBOARD_AT_RESET);
         when 6      => return bool2slv(JOY_1_AT_RESET);
         when 7      => return bool2slv(JOY_2_AT_RESET);
         when 8      => return bool2slv(KEYBOARD_AT_OSD);
         when 9      => return bool2slv(JOY_1_AT_OSD);
         when 10     => return bool2slv(JOY_2_AT_OSD);
         when 11     => return std_logic_vector(to_unsigned(ASCAL_USAGE, 16));
         when 12     => return std_logic_vector(to_unsigned(ASCAL_MODE, 16));
         when 13     => return std_logic_vector(to_unsigned(VD_ANTI_THRASHING_DELAY, 16));
         when 14     => return std_logic_vector(to_unsigned(VD_ITERATION_SIZE, 16));
         when 15     => return bool2slv(SAVE_SETTINGS);
         when others => return x"0000";
      end case;
   end function getGenConf;

   variable index           : integer;
   variable whs_page_index  : integer;
   variable whs_array_index : integer;

begin

   if falling_edge(clk_i) then

      index := to_integer(unsigned(address_i(11 downto 0)));
      whs_page_index  := to_integer(unsigned(address_i(19 downto 12)));
      whs_array_index := to_integer(unsigned(address_i(23 downto 20)));

      data_o <= x"EEEE";

      -----------------------------------------------------------------------------------
      -- Welcome & Help System: upper 4 bits of address equal SEL_WHS' upper 4 bits
      -----------------------------------------------------------------------------------

      if address_i(27 downto 24) = SEL_WHS(15 downto 12) then

         if  whs_array_index < WHS_RECORDS then
            if index = 4095 then
               data_o <= std_logic_vector(to_unsigned(WHS(whs_array_index).page_count, 16));
            else
               if index < WHS(whs_array_index).page_length(whs_page_index) then
                  data_o <= str2data(WHS_DATA, WHS(whs_array_index).page_start(whs_page_index) + index);
               else
                  data_o <= (others => '0'); -- zero-terminated strings
               end if;
            end if;
         end if;

      -----------------------------------------------------------------------------------
      -- All other selectors, which are 16-bit values
      -----------------------------------------------------------------------------------

      else

         case address_i(27 downto 12) is
            when SEL_GENERAL           => data_o <= getGenConf(index);
            when SEL_DIR_START         => data_o <= str2data(DIR_START, index);
            when SEL_CFG_FILE          => data_o <= str2data(CFG_FILE, index);
            when SEL_CORENAME          => data_o <= str2data(CORENAME, index);
            when SEL_OPTM_ITEMS        => data_o <= str2data(OPTM_ITEMS, index);
            when SEL_OPTM_MOUNT_STR    => data_o <= str2data(OPTM_S_MOUNT, index);
            when SEL_OPTM_CRTROM_STR   => data_o <= str2data(OPTM_S_CRTROM, index);
            when SEL_OPTM_SAVING_STR   => data_o <= str2data(OPTM_S_SAVING, index);
            when SEL_OPTM_GROUPS       => data_o <= std_logic(to_unsigned(OPTM_GROUPS(index), OPTM_GTC)(15)) &
                                                    std_logic(to_unsigned(OPTM_GROUPS(index), OPTM_GTC)(14)) & "0" &
                                                    std_logic(to_unsigned(OPTM_GROUPS(index), OPTM_GTC)(12)) & "0000" &
                                                    std_logic_vector(to_unsigned(OPTM_GROUPS(index), OPTM_GTC)(7 downto 0));
            when SEL_OPTM_STDSEL       => data_o <= x"000" & "000" & std_logic(to_unsigned(OPTM_GROUPS(index), OPTM_GTC)(8));
            when SEL_OPTM_LINES        => data_o <= x"000" & "000" & std_logic(to_unsigned(OPTM_GROUPS(index), OPTM_GTC)(9));
            when SEL_OPTM_START        => data_o <= x"000" & "000" & std_logic(to_unsigned(OPTM_GROUPS(index), OPTM_GTC)(10));
            when SEL_OPTM_MOUNT_DRV    => data_o <= x"000" & "000" & std_logic(to_unsigned(OPTM_GROUPS(index), OPTM_GTC)(11));
            when SEL_OPTM_HELP         => data_o <= x"000" & "000" & std_logic(to_unsigned(OPTM_GROUPS(index), OPTM_GTC)(13));
            when SEL_OPTM_SINGLESEL    => data_o <= x"000" & "000" & std_logic(to_unsigned(OPTM_GROUPS(index), OPTM_GTC)(15));
            when SEL_OPTM_CRTROM       => data_o <= x"000" & "000" & std_logic(to_unsigned(OPTM_GROUPS(index), OPTM_GTC)(16));
            when SEL_OPTM_ICOUNT       => data_o <= x"00" & std_logic_vector(to_unsigned(OPTM_SIZE, 8));
            when SEL_OPTM_DIMENSIONS   => data_o <= getDXDY(OPTM_DX, OPTM_DY, index);

            when others                => null;
         end case;
      end if;
   end if;
end process;

end architecture beh;

