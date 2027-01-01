----------------------------------------------------------------------------------
-- Debouncer for one button or joystick line (patches/0007)
--
-- result follows button once button has kept its new level for stable_time ms without a break.
-- Same entity as the Digi-Key file it replaces, so the rest of MiSTer2MEGA65 is unchanged.
--
-- At power-on, and while reset_n is low, result = initial. reset_manager.vhd needs the first: with initial = '0' its button
-- counts as pressed for the first 20 ms, and that is the power-on reset.
--
-- done by DavidH in 2026 and licensed under GPL v3
----------------------------------------------------------------------------------

library ieee;
use ieee.std_logic_1164.all;

entity debounce is
   generic (
      initial     : std_logic := '0';
      clk_freq    : integer   := 50_000_000;   -- Hz
      stable_time : integer   := 10            -- ms
   );
   port (
      clk         : in  std_logic;
      reset_n     : in  std_logic;             -- asynchronous
      button      : in  std_logic;             -- asynchronous
      result      : out std_logic
   );
end entity debounce;

architecture synthesis of debounce is

   constant C_TICKS : positive := clk_freq / 1000 * stable_time;

   -- synchroniser: button may change at any time
   signal meta      : std_logic := initial;
   signal level     : std_logic := initial;
   attribute async_reg : string;
   attribute async_reg of meta  : signal is "true";
   attribute async_reg of level : signal is "true";

   signal accepted  : std_logic := initial;
   signal ticks     : natural range 0 to C_TICKS - 1 := C_TICKS - 1;   -- still to wait

begin

   result <= accepted;

   p_debounce : process (clk, reset_n)
   begin
      if reset_n = '0' then
         meta     <= initial;
         level    <= initial;
         accepted <= initial;
         ticks    <= C_TICKS - 1;
      elsif rising_edge(clk) then
         meta  <= button;
         level <= meta;

         if level = accepted then
            ticks <= C_TICKS - 1;              -- nothing new, or it bounced back: start again
         elsif ticks /= 0 then
            ticks <= ticks - 1;
         else
            accepted <= level;
            ticks    <= C_TICKS - 1;
         end if;
      end if;
   end process p_debounce;

end architecture synthesis;
