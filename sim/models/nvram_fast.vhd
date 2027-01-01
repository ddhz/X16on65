----------------------------------------------------------------------------------
-- Commander X16 for MEGA65 -- CORE/vhdl/nvram.vhd with 0.5 ms instead of 2 s until "changed" is set, for tb rtc and tb boot
----------------------------------------------------------------------------------

library ieee;
use ieee.std_logic_1164.all;

entity nvram_fast is
   port (
      qnice_clk_i      : in  std_logic;
      qnice_ce_i       : in  std_logic;
      qnice_we_i       : in  std_logic;
      qnice_addr_i     : in  std_logic_vector(27 downto 0);
      qnice_data_i     : in  std_logic_vector(15 downto 0);
      qnice_data_o     : out std_logic_vector(15 downto 0);
      qnice_wait_o     : out std_logic;
      cpu_clk_i        : in  std_logic;
      nv_we_o          : out std_logic;
      nv_addr_o        : out std_logic_vector(6 downto 0);
      nv_data_o        : out std_logic_vector(7 downto 0);
      nv_data_i        : in  std_logic_vector(7 downto 0);
      nv_x16_we_i      : in  std_logic
   );
end entity nvram_fast;

architecture sim of nvram_fast is
begin
   i_nvram : entity work.nvram
      generic map (
         G_QUIET      => 4000
      )
      port map (
         qnice_clk_i  => qnice_clk_i,
         qnice_ce_i   => qnice_ce_i,
         qnice_we_i   => qnice_we_i,
         qnice_addr_i => qnice_addr_i,
         qnice_data_i => qnice_data_i,
         qnice_data_o => qnice_data_o,
         qnice_wait_o => qnice_wait_o,
         cpu_clk_i    => cpu_clk_i,
         nv_we_o      => nv_we_o,
         nv_addr_o    => nv_addr_o,
         nv_data_o    => nv_data_o,
         nv_data_i    => nv_data_i,
         nv_x16_we_i  => nv_x16_we_i
      ); -- i_nvram
end architecture sim;
