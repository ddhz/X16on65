----------------------------------------------------------------------------------
-- Commander X16 for MEGA65 -- simulation only: an I2C device for tb_headphones.vhd
--
-- Acknowledges its address and every byte written to it, and shows the last write that ended with a stop. A read gives
-- G_READ for every byte. `there_i` = false: it never answers. The bus needs pull-ups ('H'). A bit that changes while the
-- clock is high counts as start or stop, so a wrong hold time shows up as a broken transfer.
----------------------------------------------------------------------------------

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity i2c_slave is
   generic (
      G_ADDRESS : std_logic_vector(6 downto 0);
      G_READ    : std_logic_vector(7 downto 0)
   );
   port (
      scl_io  : inout std_logic;
      sda_io  : inout std_logic;
      there_i : in    boolean;
      count_o : out   natural := 0;                                               -- writes ended with a stop
      bytes_o : out   natural := 0;                                               -- bytes of the last one
      data_o  : out   std_logic_vector(127 downto 0) := (others => '0')           -- they, the first one in bits 7 to 0
   );
end entity i2c_slave;

architecture sim of i2c_slave is
begin

   scl_io <= 'Z';

   p_slave : process
      type state_t is (IDLE, ADDRESS, WRITING, READING);
      variable state : state_t := IDLE;
      variable bits  : natural := 0;                                              -- rising edges of this byte, 9 = acknowledge
      variable shift : std_logic_vector(7 downto 0);
      variable bytes : natural := 0;
      variable data  : std_logic_vector(127 downto 0);
   begin
      sda_io <= 'Z';
      loop
         wait on scl_io, sda_io;
         if sda_io'event and not scl_io'event and to_x01(scl_io) = '1' and to_x01(sda_io) /= to_x01(sda_io'last_value) then
            if to_x01(sda_io) = '0' then                                          -- start, also a repeated one
               state := ADDRESS;
               bits  := 0;
            else                                                                  -- stop
               if state = WRITING then
                  count_o <= count_o + 1;
                  bytes_o <= bytes;
                  data_o  <= data;
               end if;
               state := IDLE;
            end if;
         elsif scl_io'event and to_x01(scl_io) = '1' and state /= IDLE then
            bits := bits + 1;
            if bits <= 8 then
               shift := shift(6 downto 0) & to_x01(sda_io);
            elsif state = READING and to_x01(sda_io) = '1' then                   -- last byte: the master does not acknowledge
               state := IDLE;
            end if;
         elsif scl_io'event and to_x01(scl_io) = '0' and state /= IDLE then
            sda_io <= 'Z' after 300 ns;
            if bits = 8 and state = ADDRESS then
               if there_i and shift(7 downto 1) = G_ADDRESS then
                  sda_io <= '0' after 300 ns;
               else
                  state := IDLE;
               end if;
            elsif bits = 8 and state = WRITING then
               assert bytes < 16 report "more than 16 bytes" severity failure;
               data(8 * bytes + 7 downto 8 * bytes) := shift;
               bytes  := bytes + 1;
               sda_io <= '0' after 300 ns;
            elsif bits = 9 then
               bits := 0;
               if state = ADDRESS then
                  bytes := 0;
                  data  := (others => '0');
                  if shift(0) = '1' then state := READING; else state := WRITING; end if;
               end if;
            end if;
            if state = READING and bits < 8 and G_READ(7 - bits) = '0' then
               sda_io <= '0' after 300 ns;
            end if;
         end if;
      end loop;
   end process p_slave;

end architecture sim;
