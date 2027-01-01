----------------------------------------------------------------------------------
-- Commander X16 for MEGA65 -- VERA's picture in the form M2M expects
--
-- VERA gives 640x480 at one pixel per clock (800 x 525 clocks), 4 bits per colour, active-low syncs
-- and one "display enable". M2M wants active-high syncs and a horizontal and a vertical blank, each
-- covering its sync; its own display enable is not (hblank or vblank).
--
-- The blanks come from a pixel and a line counter locked to VERA's syncs, not from vga_de, which cannot
-- tell the two blanks apart. The counters run free between syncs; the numbers are those of
-- x16_mister vera/fpga/source/video/video_vga.v@3a22474. VERA's syncs never stop: with its video output
-- off, or set to composite, it still sends this timing (top.v, "faithful mux"), only black.
-- Until the first vertical sync the blanks are not aligned.
----------------------------------------------------------------------------------

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity x16_video is
   port (
      pix_clk_i   : in  std_logic;                       -- 25 MHz

      -- VERA
      vga_r_i     : in  std_logic_vector(3 downto 0);
      vga_g_i     : in  std_logic_vector(3 downto 0);
      vga_b_i     : in  std_logic_vector(3 downto 0);
      vga_hs_n_i  : in  std_logic;
      vga_vs_n_i  : in  std_logic;

      -- M2M: everything one clock later than VERA
      red_o       : out std_logic_vector(7 downto 0);
      green_o     : out std_logic_vector(7 downto 0);
      blue_o      : out std_logic_vector(7 downto 0);
      hs_o        : out std_logic;
      vs_o        : out std_logic;
      hblank_o    : out std_logic;
      vblank_o    : out std_logic
   );
end entity x16_video;

architecture rtl of x16_video is

   constant C_H_ACTIVE : natural := 640;
   constant C_H_SYNC   : natural := 640 + 16;            -- first pixel of the sync
   constant C_H_TOTAL  : natural := 800;
   constant C_V_ACTIVE : natural := 480;
   constant C_V_SYNC   : natural := 480 + 10;            -- first line of the sync; it starts at pixel 0
   constant C_V_TOTAL  : natural := 525;

   signal hs_n_d       : std_logic := '1';
   signal vs_n_d       : std_logic := '1';

   -- Expected position of the pixel now at the input
   signal x_expected   : natural range 0 to C_H_TOTAL - 1 := 0;
   signal y_expected   : natural range 0 to C_V_TOTAL - 1 := 0;

begin

   p_video : process (pix_clk_i)
      variable x : natural range 0 to C_H_TOTAL - 1;
      variable y : natural range 0 to C_V_TOTAL - 1;
   begin
      if rising_edge(pix_clk_i) then
         hs_n_d <= vga_hs_n_i;
         vs_n_d <= vga_vs_n_i;

         x := x_expected;
         y := y_expected;
         if hs_n_d = '1' and vga_hs_n_i = '0' then
            x := C_H_SYNC;
         end if;
         if vs_n_d = '1' and vga_vs_n_i = '0' then
            y := C_V_SYNC;
         end if;

         if x = C_H_TOTAL - 1 then
            x_expected <= 0;
            if y = C_V_TOTAL - 1 then
               y_expected <= 0;
            else
               y_expected <= y + 1;
            end if;
         else
            x_expected <= x + 1;
            y_expected <= y;
         end if;

         hblank_o <= '1' when x >= C_H_ACTIVE else '0';
         vblank_o <= '1' when y >= C_V_ACTIVE else '0';
         hs_o     <= not vga_hs_n_i;
         vs_o     <= not vga_vs_n_i;

         -- $F must become $FF and $0 stay $00: repeat the digit
         red_o    <= vga_r_i & vga_r_i;
         green_o  <= vga_g_i & vga_g_i;
         blue_o   <= vga_b_i & vga_b_i;
      end if;
   end process p_video;

end architecture rtl;
