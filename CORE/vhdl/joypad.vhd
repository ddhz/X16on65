----------------------------------------------------------------------------------
-- Commander X16 for MEGA65 -- the MEGA65's joysticks as the X16's SNES pads 1 and 2
--
-- Button table: README.md. Testbench: sim/tb/tb_pad.sv. Everything runs in the core's clock (cpu_clk, 8 MHz).
--
-- 1. Directions and fire (= B) come debounced from M2M, which releases them in the menu and in its resets.
-- 2. Two more buttons of a C64 gamepad are on the paddle lines: POTX = A, POTY = X. M2M gives a value from 0 (open, seen on
--    hardware) to 255 (tied to +5 V), new every 0.5 ms, bits synchronised one by one: a state counts once it has been seen
--    for 3 ms without a break. M2M does not release these lines in the menu, so menu_open_i does.
-- 3. With keys_on_i, the keys of the ROM's own keyboard pad press joystick 1's buttons, not its directions. They are taken
--    from complete scans, as in keyboard.vhd. M2M releases all keys in the menu. Keys held since a reset are ignored until released.
-- 4. A port with a mouse (mouse.vhd) has no pad: its buttons would be B and up. The keys still press joystick 1's buttons.
-- 5. ALT + RESTORE is joystick 1's Start, with or without keys_on_i: a C64 joystick has none, and some games follow the pad that
--    pressed it. Neither key is on the X16's own keyboard pad, which therefore cannot be first. Together with RUN/STOP, or with CTRL
--    and MEGA, RESTORE is the NMI (keyboard.vhd): then no Start, until RESTORE is pressed again.
----------------------------------------------------------------------------------

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity joypad is
   port (
      clk_main_i           : in  std_logic;                       -- core clock
      reset_n_i            : in  std_logic;                       -- the X16's cpu_reset_n, synchronous
      menu_open_i          : in  std_logic;                       -- M2M's menu is open: release everything
      keys_on_i            : in  std_logic;                       -- keys press joystick 1's buttons
      mouse_i              : in  std_logic_vector(2 downto 1);    -- a mouse in port 2, port 1: release that port's pad

      -- Joysticks, low active: fire, up, down, left, right
      joy_1_n_i            : in  std_logic_vector(4 downto 0);
      joy_2_n_i            : in  std_logic_vector(4 downto 0);

      -- Paddle lines
      pot1_x_i             : in  std_logic_vector(7 downto 0);
      pot1_y_i             : in  std_logic_vector(7 downto 0);
      pot2_x_i             : in  std_logic_vector(7 downto 0);
      pot2_y_i             : in  std_logic_vector(7 downto 0);

      -- Interface to the MEGA65 keyboard
      key_num_i            : in  integer range 0 to 79;           -- cycles through all MEGA65 keys
      key_pressed_n_i      : in  std_logic;                       -- low active: is key_num_i pressed right now?

      -- X16, high active: Start, Select, R, L, Y, X, B, A, Up, Down, Left, Right
      joy1_o               : out std_logic_vector(11 downto 0);
      joy2_o               : out std_logic_vector(11 downto 0)
   );
end entity joypad;

architecture beh of joypad is

   constant C_START         : natural := 11;
   constant C_SELECT        : natural := 10;
   constant C_R             : natural := 9;
   constant C_L             : natural := 8;
   constant C_Y             : natural := 7;
   constant C_X             : natural := 6;
   constant C_B             : natural := 5;
   constant C_A             : natural := 4;

   -- Above every value of a 1351 mouse (64 to 191)
   constant C_POT_PRESSED   : natural := 224;
   constant C_POT_STABLE    : natural := 24000;                   -- 3 ms

   -- Keys of the ROM's keyboard pad (kernal/drivers/x16/joystick.s, intab0) and their buttons
   type key_t is record
      key    : integer range 0 to 79;
      button : natural range 0 to 11;
   end record;
   type keys_t is array (0 to 9) of key_t;
   constant C_KEYS          : keys_t := (
      ( 1, C_START),                                              -- RETURN
      (15, C_SELECT),                                             -- left Shift, SHIFT LOCK
      (10, C_Y),                                                  -- A
      (12, C_B),                                                  -- Z
      (61, C_B),                                                  -- MEGA
      (13, C_X),                                                  -- S
      (23, C_A),                                                  -- X
      (58, C_A),                                                  -- CTRL
      (18, C_L),                                                  -- D
      (20, C_R));                                                 -- C

   -- RESTORE and its partners for the NMI and for Start
   constant C_CTRL          : natural := 0;
   constant C_MEGA          : natural := 1;
   constant C_RUN_STOP      : natural := 2;
   constant C_RESTORE       : natural := 3;
   constant C_ALT           : natural := 4;
   type numbers_t is array (0 to 4) of integer range 0 to 79;
   constant C_NMI_KEYS      : numbers_t := (58, 61, 63, 75, 66);

   -- paddle lines: 0 = port 1 X, 1 = port 1 Y, 2 = port 2 X, 3 = port 2 Y
   type count_t is array (0 to 3) of natural range 0 to C_POT_STABLE - 1;
   signal pot_high          : std_logic_vector(3 downto 0);
   signal pot_pressed       : std_logic_vector(3 downto 0) := (others => '0');
   signal pot_count         : count_t := (others => 0);

   signal image             : std_logic_vector(C_KEYS'range) := (others => '1');   -- as it comes in, active low
   signal key_num_d         : integer range 0 to 79 := 0;
   signal settle            : natural range 0 to 2 := 2;                           -- scans to wait after a reset
   signal blocked           : std_logic_vector(C_KEYS'range) := (others => '0');   -- held since the reset
   signal down              : std_logic_vector(C_KEYS'range) := (others => '0');   -- in the last complete scan

   signal nmi_image         : std_logic_vector(C_NMI_KEYS'range) := (others => '1');   -- as it comes in, active low
   signal restore_used      : std_logic := '0';                                    -- held since a reset, or was part of an NMI
   signal start             : std_logic := '0';

begin

   pot_high(0) <= '1' when unsigned(pot1_x_i) >= C_POT_PRESSED else '0';
   pot_high(1) <= '1' when unsigned(pot1_y_i) >= C_POT_PRESSED else '0';
   pot_high(2) <= '1' when unsigned(pot2_x_i) >= C_POT_PRESSED else '0';
   pot_high(3) <= '1' when unsigned(pot2_y_i) >= C_POT_PRESSED else '0';

   p_pots : process (clk_main_i)
   begin
      if rising_edge(clk_main_i) then
         for i in 0 to 3 loop
            if reset_n_i = '0' or menu_open_i = '1' then
               pot_pressed(i) <= '0';
               pot_count(i)   <= 0;
            elsif pot_high(i) = pot_pressed(i) then
               pot_count(i)   <= 0;
            elsif pot_count(i) = C_POT_STABLE - 1 then
               pot_pressed(i) <= pot_high(i);
               pot_count(i)   <= 0;
            else
               pot_count(i)   <= pot_count(i) + 1;
            end if;
         end loop;
      end if;
   end process p_pots;

   p_keys : process (clk_main_i)
      variable nmi          : std_logic;                          -- the keys that make RESTORE an NMI are down
   begin
      if rising_edge(clk_main_i) then
         for i in C_KEYS'range loop
            if key_num_i = C_KEYS(i).key then
               image(i) <= key_pressed_n_i;
            end if;
         end loop;
         for i in C_NMI_KEYS'range loop
            if key_num_i = C_NMI_KEYS(i) then
               nmi_image(i) <= key_pressed_n_i;
            end if;
         end loop;
         key_num_d <= key_num_i;

         if key_num_d = 79 and key_num_i = 0 then
            if settle /= 0 then
               settle  <= settle - 1;
               blocked <= not image;
            else
               blocked <= blocked and not image;
               down    <= not image and not blocked;
            end if;

            nmi := not nmi_image(C_RUN_STOP) or not (nmi_image(C_CTRL) or nmi_image(C_MEGA));
            if nmi_image(C_RESTORE) = '1' then
               restore_used <= '0';
               start        <= '0';
            elsif nmi = '1' or settle /= 0 then
               restore_used <= '1';
               start        <= '0';
            else
               start        <= not restore_used and not nmi_image(C_ALT);
            end if;
         end if;

         if reset_n_i = '0' then
            settle  <= 2;
            blocked <= (others => '0');
            down    <= (others => '0');
            start   <= '0';
         end if;
      end if;
   end process p_keys;

   p_out : process (clk_main_i)
      variable joy1 : std_logic_vector(11 downto 0);
      variable joy2 : std_logic_vector(11 downto 0);
   begin
      if rising_edge(clk_main_i) then
         joy1             := (others => '0');
         joy2             := (others => '0');

         joy1(3 downto 0) := not joy_1_n_i(3 downto 0);
         joy1(C_B)        := not joy_1_n_i(4);
         joy1(C_A)        := pot_pressed(0);
         joy1(C_X)        := pot_pressed(1);
         joy2(3 downto 0) := not joy_2_n_i(3 downto 0);
         joy2(C_B)        := not joy_2_n_i(4);
         joy2(C_A)        := pot_pressed(2);
         joy2(C_X)        := pot_pressed(3);

         if mouse_i(1) = '1' then
            joy1 := (others => '0');
         end if;
         if mouse_i(2) = '1' then
            joy2 := (others => '0');
         end if;

         if keys_on_i = '1' then
            for i in C_KEYS'range loop
               joy1(C_KEYS(i).button) := joy1(C_KEYS(i).button) or down(i);
            end loop;
         end if;
         joy1(C_START) := joy1(C_START) or start;

         if reset_n_i = '0' or menu_open_i = '1' then
            joy1 := (others => '0');
            joy2 := (others => '0');
         end if;
         joy1_o <= joy1;
         joy2_o <= joy2;
      end if;
   end process p_out;

end architecture beh;
