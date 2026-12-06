# frozen_string_literal: true

class AddEntryTypeToContentRecords < ActiveRecord::Migration[5.0]
  def change
    add_column :content_records, :entry_type, :string
  end
end
