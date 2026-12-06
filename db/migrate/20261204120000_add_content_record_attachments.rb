# frozen_string_literal: true

class AddContentRecordAttachments < ActiveRecord::Migration[5.0]
  def change
    add_column :general_configurations, :show_attachment_on_content_records, :boolean,
               null: false, default: false

    create_table :content_record_attachments do |t|
      t.references :content_record,
                   null: false,
                   index: { name: 'idx_content_record_attachs_on_content_record_id' },
                   foreign_key: true
      t.string :description
      t.string :attachment
      t.string :attachment_file_name_with_hash

      t.timestamps null: false
    end
  end
end
