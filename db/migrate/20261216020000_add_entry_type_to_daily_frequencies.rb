# frozen_string_literal: true

class AddEntryTypeToDailyFrequencies < ActiveRecord::Migration[5.0]
  def up
    add_column :daily_frequencies, :entry_type, :string

    remove_index :daily_frequencies, name: 'daily_frequencies_unique_with_null_columns_idx'
    execute <<-SQL.squish
      CREATE UNIQUE INDEX daily_frequencies_unique_with_null_columns_idx
      ON daily_frequencies (classroom_id, frequency_date, period, (COALESCE(entry_type, '')))
      WHERE discipline_id IS NULL AND class_number IS NULL
    SQL
  end

  def down
    execute 'DROP INDEX IF EXISTS daily_frequencies_unique_with_null_columns_idx'
    add_index :daily_frequencies, [:classroom_id, :frequency_date, :period],
              name: 'daily_frequencies_unique_with_null_columns_idx', unique: true,
              where: 'discipline_id IS NULL AND class_number IS NULL'
    remove_column :daily_frequencies, :entry_type
  end
end
