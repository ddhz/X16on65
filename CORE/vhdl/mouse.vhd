----------------------------------------------------------------------------------
-- Commander X16 for MEGA65 -- a Commodore 1351 mouse as the X16's PS/2 mouse
--
-- Testbench: sim/tb/tb_mouse.sv. Never tried with a real mouse.
-- Everything runs in the core's clock (cpu_clk, 8 MHz).
--
-- 1. A 1351 in proportional mode has its position, modulo 64, in bits 6 to 1 of the paddle values; bit 0 is noise. M2M
--    measures them every 0.5 ms. Fire = left button, up = right button.
-- 2. A mouse is recognised by itself, in either port: both paddle lines in the middle range. mouse_o tells joypad.vhd to
--    release that port's pad. This goes on in the menu and in an X16 reset.
-- 3. The X16's SMC (System Management Controller) keeps one packet, and the KERNAL fetches it every 16.8 ms: movement is
--    added up and sent every 20 ms at most, or packets would be lost.
-- 4. Menu open or X16 reset: no button, no movement, and none of it is made up for afterwards.
----------------------------------------------------------------------------------

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity mouse is
   port (
      clk_main_i           : in  std_logic;                       -- core clock
      reset_n_i            : in  std_logic;                       -- the X16's cpu_reset_n, synchronous
      menu_open_i          : in  std_logic;                       -- M2M's menu is open

      -- Joystick lines, low active, debounced
      joy_1_fire_n_i       : in  std_logic;
      joy_1_up_n_i         : in  std_logic;
      joy_2_fire_n_i       : in  std_logic;
      joy_2_up_n_i         : in  std_logic;

      -- Paddle values: 255 - time, the bits of one change up to one clock apart
      pot1_x_i             : in  std_logic_vector(7 downto 0);
      pot1_y_i             : in  std_logic_vector(7 downto 0);
      pot2_x_i             : in  std_logic_vector(7 downto 0);
      pot2_y_i             : in  std_logic_vector(7 downto 0);

      mouse_o              : out std_logic_vector(2 downto 1);    -- there is a mouse in port 2, port 1

      -- X16: {toggle, dy, dx, status} as MiSTer's hps_io gives it; right and up are positive.
      -- Status: 0, 0, sign of dy, sign of dx, 1, middle, right, left button
      ps2_mouse_o          : out std_logic_vector(24 downto 0)
   );
end entity mouse;

architecture beh of mouse is

   -- DIRECTIONS. If the pointer of a real mouse goes the wrong way, change these, and only these.
   -- True = M2M's paddle value falls when the mouse moves right / up (away from the user)
   constant C_RIGHT_FALLS   : boolean := true;
   constant C_UP_FALLS      : boolean := true;

   -- A 1351 gives 64 to 191 on a C64; some room, since M2M does not measure with the C64's clock.
   -- Nothing connected gives about 0, a gamepad's button about 255.
   constant C_POT_MIN       : natural := 48;
   constant C_POT_MAX       : natural := 207;
   constant C_SEEN          : natural := 400000;                  -- 50 ms in the range: a mouse
   constant C_GONE          : natural := 80000;                   -- 10 ms outside: no mouse
   constant C_INTERVAL      : natural := 160000;                  -- 20 ms from packet to packet at least

   constant C_PACKET_MAX    : natural := 255;                     -- largest movement in a packet, 9 bits with the sign
   constant C_SUM_MAX       : natural := 2000;

   -- 0 = port 1 X, 1 = port 1 Y, 2 = port 2 X, 3 = port 2 Y
   type pots_t is array (0 to 3) of std_logic_vector(7 downto 0);
   type refs_t is array (0 to 3) of unsigned(6 downto 0);
   signal pot               : pots_t;
   signal pot_d             : pots_t := (others => (others => '0'));
   signal value             : pots_t := (others => (others => '0'));               -- last value whose bits are all there
   signal base              : refs_t := (others => (others => '0'));               -- value up to which movement was counted

   type count_t is array (1 to 2) of natural range 0 to C_SEEN - 1;
   signal in_range          : std_logic_vector(2 downto 1);
   signal present           : std_logic_vector(2 downto 1) := (others => '0');
   signal count             : count_t := (others => 0);

   type sums_t is array (0 to 1) of signed(11 downto 0);                           -- right, up: not sent yet
   signal sum               : sums_t := (others => (others => '0'));
   signal buttons           : std_logic_vector(1 downto 0);                        -- right, left
   signal sent              : std_logic_vector(1 downto 0) := (others => '0');     -- in the last packet
   signal wait_count        : natural range 0 to C_INTERVAL - 1 := 0;
   signal packet            : std_logic_vector(23 downto 0) := (others => '0');
   signal toggle            : std_logic := '0';

   pure function middle(v : std_logic_vector(7 downto 0)) return boolean is
   begin
      return unsigned(v) >= C_POT_MIN and unsigned(v) <= C_POT_MAX;
   end function middle;

   pure function limit(v : signed(11 downto 0); max : natural) return signed is
   begin
      if v > max then
         return to_signed(max, 12);
      elsif v < -max then
         return to_signed(-max, 12);
      else
         return v;
      end if;
   end function limit;

begin

   pot         <= (pot1_x_i, pot1_y_i, pot2_x_i, pot2_y_i);

   in_range(1) <= '1' when middle(value(0)) and middle(value(1)) else '0';
   in_range(2) <= '1' when middle(value(2)) and middle(value(3)) else '0';

   buttons(0)  <= (present(1) and not joy_1_fire_n_i) or (present(2) and not joy_2_fire_n_i);
   buttons(1)  <= (present(1) and not joy_1_up_n_i)   or (present(2) and not joy_2_up_n_i);

   mouse_o     <= present;
   ps2_mouse_o <= toggle & packet;

   -- Two equal samples in a row: all bits have arrived
   p_value : process (clk_main_i)
   begin
      if rising_edge(clk_main_i) then
         pot_d <= pot;
         for i in 0 to 3 loop
            if pot(i) = pot_d(i) then
               value(i) <= pot(i);
            end if;
         end loop;
      end if;
   end process p_value;

   p_present : process (clk_main_i)
   begin
      if rising_edge(clk_main_i) then
         for p in 1 to 2 loop
            if in_range(p) = present(p) then
               count(p)   <= 0;
            elsif (present(p) = '0' and count(p) = C_SEEN - 1) or (present(p) = '1' and count(p) = C_GONE - 1) then
               present(p) <= in_range(p);
               count(p)   <= 0;
            else
               count(p)   <= count(p) + 1;
            end if;
         end loop;
      end if;
   end process p_present;

   p_packet : process (clk_main_i)
      variable diff  : signed(6 downto 0);
      variable steps : signed(6 downto 0);
      variable next_sum : sums_t;
      variable move  : sums_t;
   begin
      if rising_edge(clk_main_i) then
         next_sum := sum;

         -- Movement: difference modulo 128, two per step. A difference of 1 is noise: it does not count, and base stays, so
         -- that nothing gets lost or adds up
         for i in 0 to 3 loop
            diff := signed(unsigned(value(i)(6 downto 0)) - base(i));
            if diff < 0 then
               steps := shift_right(diff + 1, 1);                 -- towards 0
            else
               steps := shift_right(diff, 1);
            end if;
            if present(i / 2 + 1) = '0' then
               base(i) <= unsigned(value(i)(6 downto 0));          -- the first position is no movement
            elsif in_range(i / 2 + 1) = '1' then
               base(i) <= base(i) + unsigned(shift_left(steps, 1));
               if (i mod 2 = 0 and C_RIGHT_FALLS) or (i mod 2 = 1 and C_UP_FALLS) then
                  next_sum(i mod 2) := next_sum(i mod 2) - steps;
               else
                  next_sum(i mod 2) := next_sum(i mod 2) + steps;
               end if;
            end if;
         end loop;

         if wait_count /= C_INTERVAL - 1 then
            wait_count <= wait_count + 1;
         elsif menu_open_i = '1' then
            if sent /= "00" then                                  -- release the buttons
               packet     <= x"000008";
               toggle     <= not toggle;
               sent       <= "00";
               wait_count <= 0;
            end if;
         elsif sum(0) /= 0 or sum(1) /= 0 or buttons /= sent then
            move(0)     := limit(sum(0), C_PACKET_MAX);
            move(1)     := limit(sum(1), C_PACKET_MAX);
            packet      <= std_logic_vector(move(1)(7 downto 0)) & std_logic_vector(move(0)(7 downto 0)) &
                           "00" & move(1)(11) & move(0)(11) & "10" & buttons;
            toggle      <= not toggle;
            sent        <= buttons;
            wait_count  <= 0;
            next_sum(0) := next_sum(0) - move(0);                 -- the rest goes into the next packet
            next_sum(1) := next_sum(1) - move(1);
         end if;

         sum(0) <= limit(next_sum(0), C_SUM_MAX);
         sum(1) <= limit(next_sum(1), C_SUM_MAX);

         if menu_open_i = '1' or reset_n_i = '0' then
            sum <= (others => (others => '0'));
         end if;
         if reset_n_i = '0' then                                  -- ps2_to_smc_bridge.sv starts with toggle = 0
            packet     <= (others => '0');
            toggle     <= '0';
            sent       <= "00";
            wait_count <= 0;
         end if;
      end if;
   end process p_packet;

end architecture beh;
