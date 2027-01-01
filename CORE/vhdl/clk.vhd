----------------------------------------------------------------------------------
-- Commander X16 for MEGA65 -- clock generator
--
-- Based on the MiSTer2MEGA65 template's clk.vhd (sy2002 and MJoergen, 2022, GPL v3).
--
-- One MMCM: 100 MHz x 8 = 800 MHz VCO, integer divides only.
--   cpu_clk    8 MHz (/100)  CPU, VIAs, SMC, RTC; M2M's main_clk
--   pix_clk   25 MHz (/32)   VERA, YM2151; M2M's video_clk
--   mem_clk   80 MHz (/10)   SDRAM: exactly ten cycles per cpu_clk cycle, edges aligned (x16_sdram.sv relies on it)
-- Crossings between them: constraints in CORE/CORE.xdc.
--
-- The MMCM is never reset: M2M's keyboard and video run on these clocks, so stopping them would
-- take the menu and the reset button away (x16.sv:38-50 tells how that froze some MiSTer boards).
--
-- The *_rst_o resets only mean "MMCM not locked". The X16's reset is made in x16_reset.vhd.
-- CORE/CORE.xdc refers to the instance name i_clk_x16.
----------------------------------------------------------------------------------

library ieee;
use ieee.std_logic_1164.all;

library unisim;
use unisim.vcomponents.all;

library xpm;
use xpm.vcomponents.all;

entity clk is
   port (
      sys_clk_i   : in  std_logic;   -- 100 MHz board clock

      cpu_clk_o   : out std_logic;   --   8 MHz
      cpu_rst_o   : out std_logic;
      pix_clk_o   : out std_logic;   --  25 MHz
      pix_rst_o   : out std_logic;
      mem_clk_o   : out std_logic;   --  80 MHz
      mem_rst_o   : out std_logic
   );
end entity clk;

architecture rtl of clk is

   signal clkfb_mmcm   : std_logic;
   signal clkfb        : std_logic;
   signal cpu_clk_mmcm : std_logic;
   signal pix_clk_mmcm : std_logic;
   signal mem_clk_mmcm : std_logic;
   signal locked       : std_logic;
   signal not_locked   : std_logic;

begin

   i_clk_x16 : MMCME2_ADV
      generic map (
         BANDWIDTH            => "OPTIMIZED",
         CLKOUT4_CASCADE      => FALSE,
         COMPENSATION         => "ZHOLD",
         STARTUP_WAIT         => FALSE,
         CLKIN1_PERIOD        => 10.0,       -- 100 MHz
         REF_JITTER1          => 0.010,
         DIVCLK_DIVIDE        => 1,
         CLKFBOUT_MULT_F      => 8.000,      -- VCO 800 MHz
         CLKFBOUT_PHASE       => 0.000,
         CLKFBOUT_USE_FINE_PS => FALSE,
         CLKOUT0_DIVIDE_F     => 32.000,     -- 25 MHz
         CLKOUT0_PHASE        => 0.000,
         CLKOUT0_DUTY_CYCLE   => 0.500,
         CLKOUT0_USE_FINE_PS  => FALSE,
         CLKOUT1_DIVIDE       => 100,        -- 8 MHz
         CLKOUT1_PHASE        => 0.000,
         CLKOUT1_DUTY_CYCLE   => 0.500,
         CLKOUT1_USE_FINE_PS  => FALSE,
         CLKOUT2_DIVIDE       => 10,         -- 80 MHz
         CLKOUT2_PHASE        => 0.000,
         CLKOUT2_DUTY_CYCLE   => 0.500,
         CLKOUT2_USE_FINE_PS  => FALSE
      )
      port map (
         -- Output clocks
         CLKFBOUT            => clkfb_mmcm,
         CLKOUT0             => pix_clk_mmcm,
         CLKOUT1             => cpu_clk_mmcm,
         CLKOUT2             => mem_clk_mmcm,
         -- Input clock control
         CLKFBIN             => clkfb,
         CLKIN1              => sys_clk_i,
         CLKIN2              => '0',
         CLKINSEL            => '1',         -- always the primary input clock
         -- Dynamic reconfiguration: unused
         DADDR               => (others => '0'),
         DCLK                => '0',
         DEN                 => '0',
         DI                  => (others => '0'),
         DO                  => open,
         DRDY                => open,
         DWE                 => '0',
         -- Dynamic phase shift: unused
         PSCLK               => '0',
         PSEN                => '0',
         PSINCDEC            => '0',
         PSDONE              => open,
         -- Status and control
         LOCKED              => locked,
         CLKINSTOPPED        => open,
         CLKFBSTOPPED        => open,
         PWRDWN              => '0',
         RST                 => '0'
      ); -- i_clk_x16

   i_bufg_fb  : BUFG port map (I => clkfb_mmcm,   O => clkfb);
   i_bufg_cpu : BUFG port map (I => cpu_clk_mmcm, O => cpu_clk_o);
   i_bufg_pix : BUFG port map (I => pix_clk_mmcm, O => pix_clk_o);
   i_bufg_mem : BUFG port map (I => mem_clk_mmcm, O => mem_clk_o);

   ---------------------------------------------------------------------------------------------
   -- Resets while the MMCM is not locked: asserted at once, released in step with each clock
   ---------------------------------------------------------------------------------------------

   not_locked <= not locked;

   i_rst_cpu : xpm_cdc_async_rst
      generic map (RST_ACTIVE_HIGH => 1, DEST_SYNC_FF => 6)
      port map (src_arst => not_locked, dest_clk => cpu_clk_o, dest_arst => cpu_rst_o);

   i_rst_pix : xpm_cdc_async_rst
      generic map (RST_ACTIVE_HIGH => 1, DEST_SYNC_FF => 6)
      port map (src_arst => not_locked, dest_clk => pix_clk_o, dest_arst => pix_rst_o);

   i_rst_mem : xpm_cdc_async_rst
      generic map (RST_ACTIVE_HIGH => 1, DEST_SYNC_FF => 6)
      port map (src_arst => not_locked, dest_clk => mem_clk_o, dest_arst => mem_rst_o);

end architecture rtl;
