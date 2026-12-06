# frozen_string_literal: true

class AddComplementaryContentToContentRecords < ActiveRecord::Migration[5.0]
  def change
    add_column :general_configurations, :show_complementary_content_on_content_records, :boolean,
               null: false, default: false

    add_column :content_records, :complementary_content, :string, limit: 255
  end
end
